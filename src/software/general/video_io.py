"""Video and image sequence I/O for tiny-isp (Python 3.6 + Pillow 5.1.1, optional ffmpeg).

Supported inputs in load_video():
  - Animated or static .gif
  - Directory of .png / .jpg / .jpeg / .bmp images (sorted)
  - Uncompressed 8-bit .y4m (C420, C420jpeg, C420mpeg2, C444) via BT.601 integer math
  - Single still image (returns 1 frame)
  - Compressed video (.mp4, .mov, .mkv, .avi, .webm, ...) when an ffmpeg executable is
    available: $TINYISP_FFMPEG, else `ffmpeg` on PATH (ffprobe: $TINYISP_FFPROBE, PATH,
    or next to ffmpeg). ffmpeg only decodes to raw RGB; cropping/resizing is done here
    by the same code as every other input, so results do not depend on the source format.

Aspect-ratio handling (`fit`):
  - "crop"    (default) center-crop the source to the target aspect ratio, then resize
  - "stretch" resize directly (may distort)
  - "pad"     resize to fit inside the target and pad with black (letterbox)
"""

import os
import shutil
import subprocess
import tempfile

from PIL import Image

from .axis import check_frame_size

_FFMPEG_VIDEO_EXTS = (
    ".mp4",
    ".avi",
    ".mov",
    ".mkv",
    ".webm",
    ".flv",
    ".wmv",
    ".m4v",
    ".mpg",
    ".mpeg",
    ".ts",
)
_IMAGE_EXTS = (".png", ".jpg", ".jpeg", ".bmp", ".tif", ".tiff")
_SUPPORTED_Y4M_CS = ("C420", "C420jpeg", "C420mpeg2", "C444")
FIT_MODES = ("crop", "stretch", "pad")

# Precomputed BT.601 limited-range integer YUV -> RGB lookup tables
_CY = [298 * (y - 16) + 128 for y in range(256)]
_EV_R = [409 * (v - 128) for v in range(256)]
_DU_G = [-100 * (u - 128) for u in range(256)]
_EV_G = [-208 * (v - 128) for v in range(256)]
_DU_B = [516 * (u - 128) for u in range(256)]


def _ensure_parent_dir(path):
    parent = os.path.dirname(os.path.abspath(path))
    if parent and not os.path.isdir(parent):
        os.makedirs(parent)


def _clamp8(v):
    if v < 0:
        return 0
    if v > 255:
        return 255
    return v


def _resize_rgb(img, width, height, fit="crop"):
    """Convert to RGB and fit into width x height using the given aspect mode."""
    if img.mode != "RGB":
        img = img.convert("RGB")
    src_w, src_h = img.size
    if (src_w, src_h) == (width, height):
        return img
    if fit == "stretch":
        return img.resize((width, height), Image.BILINEAR)
    if fit == "crop":
        # Integer center crop to the target aspect ratio, then resize.
        if src_w * height > src_h * width:
            crop_w = max(1, (src_h * width + height // 2) // height)
            left = (src_w - crop_w) // 2
            img = img.crop((left, 0, left + crop_w, src_h))
        elif src_w * height < src_h * width:
            crop_h = max(1, (src_w * height + width // 2) // width)
            top = (src_h - crop_h) // 2
            img = img.crop((0, top, src_w, top + crop_h))
        if img.size != (width, height):
            img = img.resize((width, height), Image.BILINEAR)
        return img
    if fit == "pad":
        # Scale to fit inside the target, then letterbox / pillarbox with black.
        if src_w * height >= src_h * width:
            new_w = width
            new_h = max(1, (src_h * width + src_w // 2) // src_w)
        else:
            new_h = height
            new_w = max(1, (src_w * height + src_h // 2) // src_h)
        scaled = img if (new_w, new_h) == (src_w, src_h) else img.resize((new_w, new_h), Image.BILINEAR)
        canvas = Image.new("RGB", (width, height), (0, 0, 0))
        canvas.paste(scaled, ((width - new_w) // 2, (height - new_h) // 2))
        return canvas
    raise ValueError("fit must be one of {}, got {!r}".format(", ".join(FIT_MODES), fit))


def _load_gif(path, width, height, max_frames, fit="crop"):
    frames = []
    with open(path, "rb") as fh:
        im = Image.open(fh)
        is_animated = getattr(im, "is_animated", False)
        if not is_animated:
            return [_resize_rgb(im.copy(), width, height, fit)]
        n_frames = getattr(im, "n_frames", 1)
        limit = n_frames if max_frames is None else min(n_frames, max_frames)
        canvas = None
        for idx in range(limit):
            im.seek(idx)
            disposal = getattr(im, "disposal_method", 0)
            rgba = im.convert("RGBA")
            if canvas is None:
                canvas = rgba.copy()
            else:
                canvas = Image.alpha_composite(canvas, rgba)
            frames.append(_resize_rgb(canvas.convert("RGB"), width, height, fit))
            if disposal == 2:
                canvas = None
    return frames


def _load_dir(dirpath, width, height, max_frames, fit="crop"):
    entries = sorted(
        name
        for name in os.listdir(dirpath)
        if os.path.isfile(os.path.join(dirpath, name))
        and os.path.splitext(name)[1].lower() in _IMAGE_EXTS
    )
    if not entries:
        raise ValueError("no image files found in directory: {}".format(dirpath))
    if max_frames is not None:
        entries = entries[:max_frames]
    frames = []
    for name in entries:
        full_path = os.path.join(dirpath, name)
        with Image.open(full_path) as im:
            frames.append(_resize_rgb(im.copy(), width, height, fit))
    return frames


def _parse_y4m_header(header_line):
    text = header_line.decode("ascii", errors="replace").strip()
    if not text.startswith("YUV4MPEG2"):
        raise ValueError("not a valid YUV4MPEG2 (.y4m) file: {!r}".format(text))
    src_w = None
    src_h = None
    cs = "C420jpeg"
    for tok in text.split()[1:]:
        if tok.startswith("W"):
            src_w = int(tok[1:])
        elif tok.startswith("H"):
            src_h = int(tok[1:])
        elif tok.startswith("C"):
            cs = tok
    if src_w is None or src_h is None or src_w <= 0 or src_h <= 0:
        raise ValueError("invalid Y4M header dimensions: {!r}".format(text))
    if cs not in _SUPPORTED_Y4M_CS:
        raise ValueError(
            "unsupported Y4M colorspace {!r}; supported: {}".format(
                cs, ", ".join(_SUPPORTED_Y4M_CS)
            )
        )
    return src_w, src_h, cs


def _yuv444_to_rgb_bytes(y_plane, u_plane, v_plane, src_w, src_h):
    cy = _CY
    ev_r = _EV_R
    du_g = _DU_G
    ev_g = _EV_G
    du_b = _DU_B
    out = bytearray(src_w * src_h * 3)
    oi = 0
    for y_val, u_val, v_val in zip(y_plane, u_plane, v_plane):
        c = cy[y_val]
        r = (c + ev_r[v_val]) >> 8
        g = (c + du_g[u_val] + ev_g[v_val]) >> 8
        b = (c + du_b[u_val]) >> 8
        if r < 0:
            r = 0
        elif r > 255:
            r = 255
        if g < 0:
            g = 0
        elif g > 255:
            g = 255
        if b < 0:
            b = 0
        elif b > 255:
            b = 255
        out[oi] = r
        out[oi + 1] = g
        out[oi + 2] = b
        oi += 3
    return bytes(out)


def _yuv420_to_rgb_bytes(y_plane, u_plane, v_plane, src_w, src_h):
    cy = _CY
    ev_r = _EV_R
    du_g = _DU_G
    ev_g = _EV_G
    du_b = _DU_B
    cw = (src_w + 1) // 2
    out = bytearray(src_w * src_h * 3)
    oi = 0
    for row in range(src_h):
        y_off = row * src_w
        c_off = (row >> 1) * cw
        for col in range(src_w):
            y_val = y_plane[y_off + col]
            ci = c_off + (col >> 1)
            u_val = u_plane[ci]
            v_val = v_plane[ci]
            c = cy[y_val]
            r = (c + ev_r[v_val]) >> 8
            g = (c + du_g[u_val] + ev_g[v_val]) >> 8
            b = (c + du_b[u_val]) >> 8
            if r < 0:
                r = 0
            elif r > 255:
                r = 255
            if g < 0:
                g = 0
            elif g > 255:
                g = 255
            if b < 0:
                b = 0
            elif b > 255:
                b = 255
            out[oi] = r
            out[oi + 1] = g
            out[oi + 2] = b
            oi += 3
    return bytes(out)


def _load_y4m(path, width, height, max_frames, fit="crop"):
    frames = []
    with open(path, "rb") as fh:
        header = fh.readline()
        if not header:
            raise ValueError("empty Y4M file: {}".format(path))
        src_w, src_h, cs = _parse_y4m_header(header)
        y_size = src_w * src_h
        if cs == "C444":
            uv_size = y_size
            is_444 = True
        else:
            uv_size = ((src_w + 1) // 2) * ((src_h + 1) // 2)
            is_444 = False

        while max_frames is None or len(frames) < max_frames:
            frame_hdr = fh.readline()
            if not frame_hdr:
                break
            if not frame_hdr.startswith(b"FRAME"):
                raise ValueError(
                    "expected FRAME marker in Y4M file, got {!r}".format(frame_hdr)
                )
            y_plane = fh.read(y_size)
            u_plane = fh.read(uv_size)
            v_plane = fh.read(uv_size)
            if len(y_plane) < y_size or len(u_plane) < uv_size or len(v_plane) < uv_size:
                raise ValueError("truncated frame data in Y4M file: {}".format(path))
            if is_444:
                rgb_bytes = _yuv444_to_rgb_bytes(y_plane, u_plane, v_plane, src_w, src_h)
            else:
                rgb_bytes = _yuv420_to_rgb_bytes(y_plane, u_plane, v_plane, src_w, src_h)
            img = Image.frombytes("RGB", (src_w, src_h), rgb_bytes)
            frames.append(_resize_rgb(img, width, height, fit))

    if not frames:
        raise ValueError("no frames found in Y4M file: {}".format(path))
    return frames


def _which_executable(env_var, name, sibling_of=None):
    override = os.environ.get(env_var)
    if override:
        if os.path.isfile(override) and os.access(override, os.X_OK):
            return override
        raise ValueError("{}={!r} is not an executable file".format(env_var, override))
    found = shutil.which(name)
    if found:
        return found
    if sibling_of:
        filename = name + ".exe" if os.name == "nt" else name
        candidate = os.path.join(os.path.dirname(sibling_of), filename)
        if os.path.isfile(candidate) and os.access(candidate, os.X_OK):
            return candidate
    return None


def find_ffmpeg():
    """Return the ffmpeg executable path ($TINYISP_FFMPEG, then PATH), or None."""
    return _which_executable("TINYISP_FFMPEG", "ffmpeg")


def find_ffprobe(ffmpeg_path=None):
    """Return the ffprobe executable path ($TINYISP_FFPROBE, PATH, or next to ffmpeg)."""
    return _which_executable("TINYISP_FFPROBE", "ffprobe", sibling_of=ffmpeg_path)


def _ffmpeg_missing_error(path, ext, max_frames):
    return ValueError(
        "reading {!r} ({}) needs ffmpeg, which was not found. Install ffmpeg (or set "
        "TINYISP_FFMPEG=/path/to/ffmpeg), or convert the file first, e.g.: "
        "ffmpeg -i {} -frames:v {} clip.y4m".format(
            path, ext, path, max_frames if max_frames is not None else 24
        )
    )


def _probe_video_size(ffprobe, path):
    cmd = [
        ffprobe, "-v", "error", "-select_streams", "v:0",
        "-show_entries", "stream=width,height", "-of", "csv=p=0:s=x", path,
    ]
    try:
        out = subprocess.check_output(cmd, stderr=subprocess.STDOUT, universal_newlines=True)
    except (OSError, subprocess.CalledProcessError) as exc:
        detail = getattr(exc, "output", "") or str(exc)
        raise ValueError("ffprobe could not read {!r}: {}".format(path, detail.strip()))
    for line in out.splitlines():
        line = line.strip()
        if "x" in line:
            w_str, h_str = line.split("x", 1)
            try:
                src_w, src_h = int(w_str), int(h_str)
            except ValueError:
                continue
            if src_w > 0 and src_h > 0:
                return src_w, src_h
    raise ValueError("ffprobe found no video stream size in {!r}: {!r}".format(path, out.strip()))


def _load_ffmpeg(path, width, height, max_frames, fit="crop"):
    ext = os.path.splitext(path)[1].lower()
    ffmpeg = find_ffmpeg()
    if ffmpeg is None:
        raise _ffmpeg_missing_error(path, ext, max_frames)
    ffprobe = find_ffprobe(ffmpeg)
    if ffprobe is None:
        raise ValueError(
            "reading {!r} needs ffprobe (shipped with ffmpeg) but it was not found; "
            "set TINYISP_FFPROBE=/path/to/ffprobe".format(path)
        )
    src_w, src_h = _probe_video_size(ffprobe, path)

    # Decode only: raw RGB24 at native size, no scaling/rotation inside ffmpeg.
    cmd = [ffmpeg, "-v", "error", "-noautorotate", "-i", path, "-an", "-sn"]
    if max_frames is not None:
        cmd += ["-frames:v", str(int(max_frames))]
    cmd += ["-f", "rawvideo", "-pix_fmt", "rgb24", "-"]

    frame_bytes = src_w * src_h * 3
    frames = []
    with tempfile.TemporaryFile() as err_fh:
        proc = subprocess.Popen(cmd, stdout=subprocess.PIPE, stderr=err_fh)
        try:
            while max_frames is None or len(frames) < max_frames:
                buf = proc.stdout.read(frame_bytes)
                if not buf:
                    break
                if len(buf) < frame_bytes:
                    raise ValueError(
                        "ffmpeg returned a truncated frame ({} of {} bytes) for {!r}".format(
                            len(buf), frame_bytes, path
                        )
                    )
                img = Image.frombytes("RGB", (src_w, src_h), buf)
                frames.append(_resize_rgb(img, width, height, fit))
        finally:
            proc.stdout.close()
            returncode = proc.wait()
        err_fh.seek(0)
        err_text = err_fh.read().decode("utf-8", errors="replace").strip()

    if returncode != 0:
        raise ValueError("ffmpeg failed to decode {!r}: {}".format(path, err_text))
    if not frames:
        raise ValueError("ffmpeg decoded no frames from {!r}".format(path))
    return frames


def load_video(path, width=160, height=120, max_frames=24, fit="crop"):
    """Load video or image input and return a list of WxH PIL RGB Images.

    width/height must be legal chip frame sizes (multiples of 4 in 4..1020).
    fit selects aspect-ratio handling: "crop" (default), "stretch", or "pad".
    """
    check_frame_size(width, height)
    if fit not in FIT_MODES:
        raise ValueError("fit must be one of {}, got {!r}".format(", ".join(FIT_MODES), fit))
    if not os.path.exists(path):
        raise FileNotFoundError("input path does not exist: {}".format(path))

    if os.path.isdir(path):
        return _load_dir(path, width, height, max_frames, fit)

    ext = os.path.splitext(path)[1].lower()
    if ext in _FFMPEG_VIDEO_EXTS:
        return _load_ffmpeg(path, width, height, max_frames, fit)
    if ext == ".y4m":
        return _load_y4m(path, width, height, max_frames, fit)
    if ext == ".gif":
        return _load_gif(path, width, height, max_frames, fit)

    with Image.open(path) as im:
        return [_resize_rgb(im.copy(), width, height, fit)]


def save_gif(frames, path, fps=12):
    """Save a list of PIL RGB Images as a looping animated GIF."""
    if not frames:
        raise ValueError("frames must be non-empty")
    _ensure_parent_dir(path)
    duration_ms = max(10, int(round(1000.0 / float(fps))))
    rgb_frames = [f.convert("RGB") if f.mode != "RGB" else f for f in frames]
    rgb_frames[0].save(
        path,
        format="GIF",
        save_all=True,
        append_images=rgb_frames[1:],
        duration=duration_ms,
        loop=0,
        disposal=2,
    )
    return path


def save_png_frames(frames, dirpath):
    """Save frames as lossless RGB PNGs named frame_0000.png, frame_0001.png, ..."""
    if not frames:
        raise ValueError("frames must be non-empty")
    if not os.path.isdir(dirpath):
        os.makedirs(dirpath)
    paths = []
    for idx, frame in enumerate(frames):
        out_path = os.path.join(dirpath, "frame_{:04d}.png".format(idx))
        rgb = frame.convert("RGB") if frame.mode != "RGB" else frame
        rgb.save(out_path, format="PNG")
        paths.append(out_path)
    return paths


def save_sprite(frames, path):
    """Stack all frames vertically into ONE lossless RGB PNG sprite sheet."""
    if not frames:
        raise ValueError("frames must be non-empty")
    width, height = frames[0].size
    for idx, frame in enumerate(frames):
        if frame.size != (width, height):
            raise ValueError(
                "frame {} size {} does not match frame 0 size {}".format(
                    idx, frame.size, (width, height)
                )
            )
    _ensure_parent_dir(path)
    sprite = Image.new("RGB", (width, height * len(frames)))
    for idx, frame in enumerate(frames):
        rgb = frame.convert("RGB") if frame.mode != "RGB" else frame
        sprite.paste(rgb, (0, idx * height))
    sprite.save(path, format="PNG")
    return path


def save_y4m(frames, path, fps=12, colorspace="C444"):
    """Save PIL RGB frames to an 8-bit uncompressed YUV4MPEG2 (.y4m) file."""
    if not frames:
        raise ValueError("frames must be non-empty")
    if colorspace not in _SUPPORTED_Y4M_CS:
        raise ValueError(
            "unsupported Y4M colorspace {!r}; supported: {}".format(
                colorspace, ", ".join(_SUPPORTED_Y4M_CS)
            )
        )
    width, height = frames[0].size
    for idx, frame in enumerate(frames):
        if frame.size != (width, height):
            raise ValueError(
                "frame {} size {} does not match frame 0 size {}".format(
                    idx, frame.size, (width, height)
                )
            )

    _ensure_parent_dir(path)
    fps_int = max(1, int(round(fps)))
    header = "YUV4MPEG2 W{} H{} F{}:1 Ip A1:1 {}\n".format(
        width, height, fps_int, colorspace
    ).encode("ascii")

    is_444 = colorspace == "C444"
    cw = (width + 1) // 2
    ch = (height + 1) // 2
    y_size = width * height

    with open(path, "wb") as fh:
        fh.write(header)
        for frame in frames:
            rgb = frame.convert("RGB") if frame.mode != "RGB" else frame
            pixels = rgb.getdata()
            y_buf = bytearray(y_size)
            u_full = bytearray(y_size)
            v_full = bytearray(y_size)
            for idx, (r, g, b) in enumerate(pixels):
                y_val = ((66 * r + 129 * g + 25 * b + 128) >> 8) + 16
                u_val = ((-38 * r - 74 * g + 112 * b + 128) >> 8) + 128
                v_val = ((112 * r - 94 * g - 18 * b + 128) >> 8) + 128
                y_buf[idx] = _clamp8(y_val)
                u_full[idx] = _clamp8(u_val)
                v_full[idx] = _clamp8(v_val)

            fh.write(b"FRAME\n")
            fh.write(y_buf)
            if is_444:
                fh.write(u_full)
                fh.write(v_full)
            else:
                u_sub = bytearray(cw * ch)
                v_sub = bytearray(cw * ch)
                for cy in range(ch):
                    y0 = min(cy * 2, height - 1)
                    y1 = min(cy * 2 + 1, height - 1)
                    row0 = y0 * width
                    row1 = y1 * width
                    out_row = cy * cw
                    for cx in range(cw):
                        x0 = min(cx * 2, width - 1)
                        x1 = min(cx * 2 + 1, width - 1)
                        i00 = row0 + x0
                        i01 = row0 + x1
                        i10 = row1 + x0
                        i11 = row1 + x1
                        u_sub[out_row + cx] = (
                            u_full[i00] + u_full[i01] + u_full[i10] + u_full[i11] + 2
                        ) >> 2
                        v_sub[out_row + cx] = (
                            v_full[i00] + v_full[i01] + v_full[i10] + v_full[i11] + 2
                        ) >> 2
                fh.write(u_sub)
                fh.write(v_sub)
    return path
