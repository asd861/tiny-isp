// The run as written by gen/gen.py: segments, frames, pixels and expected values.

class spu_frame extends uvm_object;
  `uvm_object_utils(spu_frame)
  int          index, seg;
  frame_kind_e kind;
  int          sub, at, pend, hint;
  int          base, npix;
  shadow_t     sh;
  bit          check_stats;
  int          n, delta, prev;
  stats_t      st;
  function new(string name = "spu_frame"); super.new(name); endfunction
  function int last_px(); return base + npix; endfunction
  // number of pixels the unpack stage may accept
  function int limit(); return (kind == F_ERROR) ? base + at : base + npix; endfunction
  function bit publishes(); return kind == F_NORMAL || kind == F_DONE_ONLY; endfunction
endclass

class spu_segment extends uvm_object;
  `uvm_object_utils(spu_segment)
  static_t st;
  int      w, h;
  int      first, count;     // frame range
  function new(string name = "spu_segment"); super.new(name); endfunction
endclass

class spu_scenario extends uvm_object;
  `uvm_object_utils(spu_scenario)
  spu_segment segs[$];
  spu_frame   frames[$];
  int         npx;
  bit [18:0]  px[][6];       // [pixel][link]

  function new(string name = "spu_scenario"); super.new(name); endfunction

  local function int get_int(int fd);
    int v;
    if ($fscanf(fd, "%d", v) != 1) `uvm_fatal("SCEN", "scen.txt is too short")
    return v;
  endfunction

  function void load(string dir);
    int fd, nseg;
    bit [191:0] rec;
    fd = $fopen({dir, "/scen.txt"}, "r");
    if (fd == 0) `uvm_fatal("SCEN", {"cannot open ", dir, "/scen.txt"})
    nseg = get_int(fd);
    npx  = get_int(fd);
    for (int s = 0; s < nseg; s++) begin
      spu_segment seg = spu_segment::type_id::create("seg");
      seg.st.ov   = get_int(fd);  seg.st.gray = get_int(fd);
      seg.st.hp   = get_int(fd);  seg.st.vp   = get_int(fd);
      seg.st.lsb  = get_int(fd);
      seg.w       = get_int(fd);  seg.h       = get_int(fd);
      seg.st.w_code = get_int(fd); seg.st.h_code = get_int(fd);
      seg.count   = get_int(fd);
      seg.first   = frames.size();
      segs.push_back(seg);
      for (int f = 0; f < seg.count; f++) begin
        spu_frame fr = spu_frame::type_id::create("fr");
        fr.index = frames.size();
        fr.seg   = s;
        fr.kind  = frame_kind_e'(get_int(fd));
        fr.sub   = get_int(fd);  fr.at   = get_int(fd);
        fr.pend  = get_int(fd);  fr.hint = get_int(fd);
        fr.base  = get_int(fd);  fr.npix = get_int(fd);
        fr.sh.split_en = get_int(fd);  fr.sh.split_x = get_int(fd);
        fr.sh.en_blc   = get_int(fd);  fr.sh.en_dpc  = get_int(fd);
        fr.sh.blc      = get_int(fd);  fr.sh.dth     = get_int(fd);
        fr.sh.en_wb    = get_int(fd);  fr.sh.gr      = get_int(fd);
        fr.sh.gg       = get_int(fd);  fr.sh.gb      = get_int(fd);
        fr.sh.en_gam   = get_int(fd);  fr.sh.gsel    = get_int(fd);
        fr.sh.en_shp   = get_int(fd);  fr.sh.fx      = get_int(fd);
        fr.sh.k        = get_int(fd);  fr.sh.cor     = get_int(fd);
        fr.sh.auto_ae  = get_int(fd);  fr.sh.lo      = get_int(fd);
        fr.sh.hi       = get_int(fd);
        fr.check_stats = get_int(fd);
        fr.n           = get_int(fd);
        fr.st.mean     = get_int(fd);  fr.st.chi     = get_int(fd);
        fr.st.clo      = get_int(fd);  fr.st.r       = get_int(fd);
        fr.st.g        = get_int(fd);  fr.st.b       = get_int(fd);
        fr.delta       = get_int(fd);  fr.prev       = get_int(fd);
        fr.st.delta    = fr.delta[3:0];
        fr.st.latency  = 56;
        frames.push_back(fr);
      end
    end
    $fclose(fd);
    px = new[npx];
    fd = $fopen({dir, "/px.bin"}, "rb");
    if (fd == 0) `uvm_fatal("SCEN", {"cannot open ", dir, "/px.bin"})
    for (int i = 0; i < npx; i++) begin
      if ($fread(rec, fd) != 24) `uvm_fatal("SCEN", "px.bin is too short")
      for (int k = 0; k < 6; k++) px[i][k] = rec[(5 - k) * 32 +: 19];
    end
    $fclose(fd);
    `uvm_info("SCEN", $sformatf("%0d segments, %0d frames, %0d pixels", segs.size(),
                                frames.size(), npx), UVM_LOW)
  endfunction
endclass
