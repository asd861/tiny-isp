"""Convert direct .nib pins or an OTU .axis trace to the Stage 0 RGB565 stream."""

import argparse
from pathlib import Path

from general import axis, nibble
from .in_unpack import process_stream


def _pin_header(path):
    """Read the leading key=value comments written by general encode and the UI."""
    meta = {}
    with path.open(encoding='utf-8') as stream:
        for line in stream:
            line = line.strip()
            if not line:
                continue
            if not line.startswith('#'):
                break
            for field in line[1:].split():
                key, sep, value = field.partition('=')
                if sep:
                    meta[key.lower()] = value
    return meta


def _unpack(args):
    split = dict(split_demo_en=args.split_demo_en, split_x=args.split_x)
    if args.source.suffix.lower() == '.axis':
        if any(v is not None for v in (args.width, args.height, args.fmt, args.nibble_lsb_first,
                                       args.href_pol, args.vsync_pol)):
            raise ValueError('Pin options only apply to .nib input')
        beats, info = axis.read_trace(args.source)
        if (info.fmt != 'RGB565' or info.frames < 1 or
                len(beats) != info.frames * info.width * info.height):
            raise ValueError('Expected an RGB565 OTU trace matching its frame dimensions')
        output = process_stream(None, info.width, info.height, ov_mode=1, otu_beats=beats, **split)
        return output, info, 'ov_mode=1'

    if args.source.suffix.lower() != '.nib':
        raise ValueError('Expected .nib or .axis input')
    meta = _pin_header(args.source)

    def setting(name, default=None):
        value = getattr(args, name)
        if value is None:
            value = meta.get(name, default)
        if value is None:
            raise ValueError('Missing {} in .nib header, supply --{}'.format(name, name))
        return int(value)

    width, height = setting('width'), setting('height')
    fmt = args.fmt or meta.get('format', meta.get('fmt', 'RGB565')).upper()
    if fmt not in nibble.FORMATS:
        raise ValueError('Unsupported .nib format {!r}'.format(fmt))
    pins = {key: setting(key, 0) for key in ('nibble_lsb_first', 'href_pol', 'vsync_pol')}
    output = process_stream(nibble.read_nibble_trace(args.source), width, height,
                            fmt_gray8=int(fmt == 'GRAY8'), **pins, **split)
    frames = len(output) // (width * height)
    if 'frames' in meta and int(meta['frames']) != frames:
        raise ValueError('Decoded frame count does not match .nib header')
    config = 'ov_mode=0 pin_fmt={} '.format(fmt) + ' '.join(
        '{}={}'.format(key, value) for key, value in pins.items())
    return output, axis.StreamInfo(width, height, frames, 'RGB565'), config


def main(argv=None):
    parser = argparse.ArgumentParser(description=__doc__)
    commands = parser.add_subparsers(dest='command')
    commands.required = True
    run = commands.add_parser('run', help='Unpack .nib or tag .axis frames')
    run.add_argument('--in', dest='source', type=Path, required=True)
    run.add_argument('--out', dest='target', type=Path, required=True)
    run.add_argument('--memh', action='store_true', help='Write a sibling 19-bit .memh')
    run.add_argument('--split-demo-en', type=int, choices=(0, 1), default=0)
    run.add_argument('--split-x', type=int, choices=range(256), metavar='0..255', default=40,
                     help='SPLIT_X register code, raw columns x < 2 * code (default 40)')
    pins = run.add_argument_group('.nib options (override the pin trace header)')
    pins.add_argument('--width', type=int)
    pins.add_argument('--height', type=int)
    pins.add_argument('--fmt', type=str.upper, choices=nibble.FORMATS)
    pins.add_argument('--nibble-lsb-first', type=int, choices=(0, 1))
    pins.add_argument('--href-pol', type=int, choices=(0, 1))
    pins.add_argument('--vsync-pol', type=int, choices=(0, 1))
    args = parser.parse_args(argv)

    if args.target.suffix.lower() != '.axis':
        parser.error('Expected an .axis output path')
    outputs = [args.target]
    if args.memh:
        outputs.append(args.target.with_suffix('.memh'))
    try:
        for index, path in enumerate(outputs):
            if path.exists() and (not path.is_file() or path.samefile(args.source) or
                                  any(p.exists() and path.samefile(p) for p in outputs[:index])):
                raise ValueError('Choose separate input and output files')
        output, info, config = _unpack(args)
        comment = 'spu_in_unpack {} split_demo_en={} split_x={}'.format(
            config, args.split_demo_en, args.split_x)
        axis.write_trace(args.target, output, info, comments=(comment,), annotate=True)
        if args.memh:
            axis.write_memh(outputs[1], output)
    except (ValueError, OSError) as exc:
        parser.error(str(exc))
    print('{} frames, {} RGB565 pixels -> {}'.format(info.frames, len(output), args.target))
    return 0


if __name__ == '__main__':
    raise SystemExit(main())
