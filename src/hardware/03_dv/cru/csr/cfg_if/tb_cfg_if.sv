// Self-checking unit testbench for `cfg_if`.
// Every expected value comes from 00_spec/cru/csr/cfg_if/cfg_if.md.
//
//   +SET=min  address 6'h00, write data 8'h00, read data 8'h00
//   +SET=max  address 6'h3F, write data 8'hFF, read data 8'hFF
//   +VCD      write waves to cfg_if_<set>.vcd
//
// Three layers of checking:
//   1. Directed checks (chk) with values worked out from the spec, inside every frame task.
//   2. A reference model, compared with every output 2 ns after each cfg_sck edge and 1 ns
//      before the next one.
//   3. Two monitors: outputs may change only at a cfg_sck edge or at reset, and
//      req_addr/req_wdata must hold for the time given in spec section 4.
//
// Timing: the host changes sio_in at the falling edge, the DUT samples it at the rising edge.
// rd_data never changes at a falling edge, where the DUT samples it.
// Every stimulus task starts and ends with cfg_sck = 0, at the time of a falling edge.

`timescale 1ns/1ps

module tb_cfg_if;

  localparam time TIMEOUT       = 50ms;
  localparam int  RANDOM_FRAMES = 1500;
  localparam int  RANDOM_BITS   = 6000;
  localparam int  MAX_PRINT     = 100;

  // ---------------------------------------------------------------- DUT signals
  logic       cfg_sck = 1'b0;
  logic       rst_n   = 1'b1;
  logic       sio_in  = 1'b1;
  logic [7:0] rd_data = 8'h00;
  wire        sio_out, sio_oe, wr_req_tog, rd_req_tog;
  wire  [5:0] req_addr;
  wire  [7:0] req_wdata;

  cfg_if dut (
    .cfg_sck(cfg_sck), .rst_n(rst_n),
    .sio_in(sio_in), .sio_out(sio_out), .sio_oe(sio_oe),
    .wr_req_tog(wr_req_tog), .rd_req_tog(rd_req_tog),
    .req_addr(req_addr), .req_wdata(req_wdata), .rd_data(rd_data)
  );

  // ---------------------------------------------------------------- bookkeeping
  int         errors = 0;
  int         checks = 0;
  string      set_name = "";
  string      test_name = "init";
  logic [5:0] SA;           // address of the selected set
  logic [7:0] SD;           // write and read data of the selected set
  bit         started = 1'b0;   // set at the first reset; outputs are unknown before it

  function automatic void fail(input string name, input logic [7:0] act, input logic [7:0] exp);
    errors++;
    if (errors <= MAX_PRINT)
      $display("ERROR t=%0t [%s] %s expected=%h (%b) actual=%h (%b)",
               $time, test_name, name, exp, exp, act, act);
    if (errors == MAX_PRINT) $display("ERROR more errors are counted but not printed");
  endfunction

  function automatic void chk(input string name, input logic [7:0] act, input logic [7:0] exp);
    checks++;
    if (act !== exp) fail(name, act, exp);
  endfunction

  task automatic start_test(input string name);
    test_name = name;
    $display("INFO  t=%0t test: %s", $time, name);
  endtask

  // ---------------------------------------------------------------- reference model
  // Written from the frame tables (spec sections 4 and 6.2): m_pos is the number of the bit that
  // the next rising edge samples; 0 = idle, waiting for START.
  int         m_pos;
  bit         m_illegal = 1'b0;   // set by t_illegal_states only
  logic       m_rd, m_wr_tog, m_rd_tog, m_oe, m_out;
  logic [5:0] m_addr;
  logic [7:0] m_wdata;

  always @(posedge cfg_sck or negedge rst_n) begin
    if (!rst_n) begin
      m_pos     <= 0;
      m_illegal <= 1'b0;
      m_rd      <= 1'b0;
      m_wr_tog  <= 1'b0;
      m_rd_tog  <= 1'b0;
      m_addr    <= 6'h00;
      m_wdata   <= 8'h00;
    end else if (m_illegal) begin
      m_illegal <= 1'b0;
      m_pos     <= 0;
    end else if (m_pos == 0) begin
      if (sio_in === 1'b0) m_pos <= 1;
    end else begin
      m_pos <= (m_pos == ((m_pos > 1 && m_rd) ? 18 : 16)) ? 0 : m_pos + 1;
      if (m_pos == 1) m_rd <= sio_in;
      if (m_pos >= 2 && m_pos <= 7) m_addr <= {m_addr[4:0], sio_in};
      if (m_pos == 7 && m_rd) m_rd_tog <= !m_rd_tog;
      if (m_pos >= 8 && m_pos <= 15 && !m_rd) m_wdata <= {m_wdata[6:0], sio_in};
      if (m_pos == 16 && !m_rd && sio_in === 1'b1) m_wr_tog <= !m_wr_tog;
    end
  end

  // After the rising edge of bit n, m_pos = n + 1. The chip drives after bits 9 to 16.
  always @(negedge cfg_sck or negedge rst_n) begin
    if (!rst_n) begin
      m_oe  <= 1'b0;
      m_out <= 1'b0;
    end else if (!m_illegal && m_rd && m_pos >= 10 && m_pos <= 17) begin
      m_oe  <= 1'b1;
      m_out <= rd_data[17 - m_pos];
    end else begin
      m_oe  <= 1'b0;
      m_out <= 1'b0;
    end
  end

  // A mismatch that lasts for many clocks is reported once, and again if its values change.
  string seen [string];

  function automatic void mon(input string name, input logic [7:0] act, input logic [7:0] exp);
    string key;
    checks++;
    if (act === exp) begin
      if (seen.exists(name)) seen.delete(name);
    end else begin
      key = $sformatf("%b/%b", act, exp);
      if (!seen.exists(name) || seen[name] != key) begin
        seen[name] = key;
        fail({"(model) ", name}, act, exp);
      end
    end
  endfunction

  function automatic void compare_model();
    mon("wr_req_tog", 8'(wr_req_tog), 8'(m_wr_tog));
    mon("rd_req_tog", 8'(rd_req_tog), 8'(m_rd_tog));
    mon("req_addr",   8'(req_addr),   8'(m_addr));
    mon("req_wdata",  req_wdata,      m_wdata);
    mon("sio_oe",     8'(sio_oe),     8'(m_oe));
    mon("sio_out",    8'(sio_out),    8'(m_out));
  endfunction

  // ---------------------------------------------------------------- monitors
  realtime    last_event = 0;     // last cfg_sck edge or reset assertion
  int         n_wr = 0, n_rd = 0; // toggles seen outside reset
  int         n_wr_up = 0, n_wr_dn = 0, n_rd_up = 0, n_rd_dn = 0;
  int         n_oe = 0;           // rising edges at which the chip drives the line
  int         since_wr = 1000, since_rd = 1000, since_data = 1000;  // rising edges since then
  logic       p_wr = 1'b0, p_rd = 1'b0;
  logic [5:0] p_addr = '0;
  logic [7:0] p_wdata = '0;

  always @(posedge cfg_sck) if (sio_oe === 1'b1) n_oe++;

  always @(cfg_sck) begin
    last_event = $realtime;
    #2;
    if (started) compare_model();
    if (started && rst_n === 1'b1 && cfg_sck === 1'b1) begin
      since_wr++; since_rd++; since_data++;
      if (wr_req_tog !== p_wr) begin
        since_wr = 0;
        checks++;                 // "complete at least one period before wr_req_tog changes"
        if (since_data < 1 || req_addr !== p_addr || req_wdata !== p_wdata)
          fail("address or data changed together with wr_req_tog", req_wdata, p_wdata);
      end
      if (rd_req_tog !== p_rd) since_rd = 0;
      if (req_addr !== p_addr) begin
        since_data = 0;
        checks++;                 // bit 2 of the next frame: 3 edges after bit 16
        if (since_wr < 3) fail("req_addr changed too early after wr_req_tog", 8'(since_wr), 8'd3);
        checks++;                 // bit 2 of the next frame: 14 edges after bit 7 of a read
        if (since_rd > 0 && since_rd < 14)
          fail("req_addr changed too early after rd_req_tog", 8'(since_rd), 8'd14);
      end
      if (req_wdata !== p_wdata) begin
        since_data = 0;
        checks++;                 // bit 8 of the next frame: 9 edges after bit 16
        if (since_wr < 9) fail("req_wdata changed too early after wr_req_tog", 8'(since_wr), 8'd9);
      end
    end
    p_wr = wr_req_tog; p_rd = rd_req_tog; p_addr = req_addr; p_wdata = req_wdata;
  end

  always @(negedge rst_n) begin
    started    = 1'b1;
    last_event = $realtime;
    since_wr   = 1000; since_rd = 1000; since_data = 1000;
    p_wr = 1'b0; p_rd = 1'b0; p_addr = '0; p_wdata = '0;
  end

  always @(wr_req_tog)
    if (started && rst_n === 1'b1) begin
      n_wr++;
      if (wr_req_tog === 1'b1) n_wr_up++; else n_wr_dn++;
    end
  always @(rd_req_tog)
    if (started && rst_n === 1'b1) begin
      n_rd++;
      if (rd_req_tog === 1'b1) n_rd_up++; else n_rd_dn++;
    end

  always @(sio_out or sio_oe or wr_req_tog or rd_req_tog or req_addr or req_wdata)
    if (started) begin
      checks++;
      if ($realtime - last_event > 1.0)
        fail("an output changed away from a cfg_sck edge or reset; {oe,out,wr,rd}",
             {4'h0, sio_oe, sio_out, wr_req_tog, rd_req_tog}, {4'h0, m_oe, m_out, m_wr_tog, m_rd_tog});
    end

  // ---------------------------------------------------------------- serial host
  // What the line carries in bits 8 to 18 of a read frame.
  typedef enum int {F_ZERO, F_ONE, F_RANDOM, F_X, F_LOOPBACK} fill_t;
  // What rd_data does. "Window" = from just before the falling edge after bit 9
  // to just after the falling edge after bit 16.
  typedef enum int {R_STABLE,     // the value, always
                    R_X,          // X outside the window
                    R_INV,        // inverted outside the window
                    R_RANDOM,     // random outside the window
                    R_BIT_X,      // at each sampling edge only the needed bit is right, others X
                    R_BIT_INV     // same, others inverted
                    } rdm_t;

  fill_t      fill = F_X;
  rdm_t       rdm  = R_X;
  int         t_lo = 50, t_hi = 50;     // half periods in ns, at least 12
  bit         rnd_time = 1'b0;          // random half periods for every bit
  bit         tight = 1'b0;             // sio_in is right only 2 ns before to 3 ns after the edge
  int         pause_bit = -1;           // pause in this bit of the frame
  bit         pause_lvl = 1'b0;         // cfg_sck level of the pause
  logic [7:0] rdv = 8'h00;              // read data of the current frame
  logic       h_out, h_oe;              // the line as the host sees it at the last rising edge
  logic       cur_v;

  function automatic logic [7:0] rd_value(input int b, input bit rd, input bit high);
    logic [7:0] one;
    bit         inside_w;
    inside_w = rd && (b <= 16) && (b >= (high ? 9 : 10));
    one = (rd && high && inside_w) ? (8'h01 << (16 - b)) : 8'h00;   // bit sampled at the next fall
    case (rdm)
      R_STABLE:  return rdv;
      R_X:       return inside_w ? rdv : 8'hxx;
      R_INV:     return inside_w ? rdv : ~rdv;
      R_RANDOM:  return inside_w ? rdv : 8'($urandom());
      R_BIT_X:   begin
        for (int i = 0; i < 8; i++) rd_value[i] = one[i] ? rdv[i] : 1'bx;
        return rd_value;
      end
      default:   return rdv ^ ~one;
    endcase
  endfunction

  // Long pause: the inputs move, every output must hold.
  task automatic pause_here();
    logic       s;
    logic [7:0] r;
    s = sio_in;
    r = rd_data;
    for (int i = 0; i < 8; i++) begin
      sio_in  = (i == 6) ? 1'bx : i[0];
      rd_data = (i == 6) ? 8'hxx : (i[0] ? ~r : 8'($urandom()));
      #60;
      compare_model();
    end
    sio_in  = s;
    rd_data = r;
    #60;
  endtask

  // Low half of bit b, then the rising edge that samples it.
  task automatic bit_rise(input logic v, input int b = 0, input bit rd = 1'b0);
    if (rnd_time) begin
      t_lo = $urandom_range(12, 90);
      t_hi = $urandom_range(12, 90);
    end
    cur_v = v;
    sio_in <= tight ? ~v : v;
    #3;
    if (rd && b >= 8 && fill == F_LOOPBACK) begin
      cur_v  = (sio_oe === 1'b1) ? sio_out : 1'bx;
      sio_in = cur_v;
    end
    rd_data = rd_value(b, rd, 1'b0);
    if (pause_bit == b && !pause_lvl) pause_here();
    #(t_lo - 5);
    sio_in = cur_v;
    #1;
    compare_model();
    h_oe  = sio_oe;
    h_out = sio_out;
    #1;
    cfg_sck = 1'b1;
  endtask

  // High half of bit b, then the falling edge.
  task automatic bit_fall(input int b = 0, input bit rd = 1'b0);
    #3;
    if (tight) sio_in = ~cur_v;
    if (pause_bit == b && pause_lvl) pause_here();
    #(t_hi / 2 - 3);
    rd_data = rd_value(b, rd, 1'b1);
    #(t_hi - t_hi / 2 - 1);
    compare_model();
    #1;
    cfg_sck = 1'b0;
  endtask

  task automatic send_bit(input logic v, input int b = 0, input bit rd = 1'b0);
    bit_rise(v, b, rd);
    bit_fall(b, rd);
  endtask

  // Idle clocks with the line at 1.
  task automatic ones(input int n);
    repeat (n) send_bit(1'b1);
  endtask

  // Value the host puts on the line for bit b.
  function automatic logic wr_bit(input int b, input logic [5:0] a, input logic [7:0] d,
                                  input logic stop);
    if (b < 2)   return 1'b0;
    if (b <= 7)  return a[7 - b];
    if (b <= 15) return d[15 - b];
    return stop;
  endfunction

  function automatic logic rd_bit(input int b, input logic [5:0] a, input logic last);
    if (b == 0)  return 1'b0;
    if (b == 1)  return 1'b1;
    if (b <= 7)  return a[7 - b];
    if (b == 18 && last !== 1'bz) return last;
    case (fill)
      F_ZERO:   return 1'b0;
      F_ONE:    return 1'b1;
      F_RANDOM: return 1'($urandom());
      default:  return 1'bx;
    endcase
  endfunction

  // ---------------------------------------------------------------- directed frames
  // Expected toggle levels, kept by the test, not by the model.
  logic x_wr = 1'b0, x_rd = 1'b0;

  task automatic do_write(input logic [5:0] a, input logic [7:0] d, input logic stop = 1'b1);
    int n0, r0;
    n0 = n_wr;
    r0 = n_rd;
    for (int b = 0; b <= 16; b++) begin
      if (b == 16) begin
        chk("write: req_wdata complete before bit 16", req_wdata, d);
        chk("write: wr_req_tog still old before bit 16", 8'(wr_req_tog), 8'(x_wr));
      end
      bit_rise(wr_bit(b, a, d, stop), b, 1'b0);
      chk("write: sio_oe stays 0", 8'(h_oe), 8'h00);
      chk("write: sio_out stays 0", 8'(h_out), 8'h00);
      #2;
      if (b == 7)  chk("write: req_addr after bit 7", 8'(req_addr), 8'(a));
      if (b == 15) chk("write: wr_req_tog old after bit 15", 8'(wr_req_tog), 8'(x_wr));
      if (b == 16) begin
        if (stop) x_wr = ~x_wr;
        chk(stop ? "write: wr_req_tog changes at bit 16" : "write: STOP=0, no wr_req_tog change",
            8'(wr_req_tog), 8'(x_wr));
        chk("write: req_addr at bit 16", 8'(req_addr), 8'(a));
        chk("write: req_wdata at bit 16", req_wdata, d);
      end
      bit_fall_after2(b, 1'b0);
    end
    chk("write: number of wr_req_tog changes", 8'(n_wr - n0), 8'(stop));
    chk("write: number of rd_req_tog changes", 8'(n_rd - r0), 8'h00);
  endtask

  // bit_fall for callers that have already spent 2 ns after the rising edge.
  task automatic bit_fall_after2(input int b, input bit rd);
    t_hi -= 2;
    bit_fall(b, rd);
    t_hi += 2;
  endtask

  // last = value of bit 18; Z means "as the other ignored bits".
  task automatic do_read(input logic [5:0] a, input logic [7:0] d, input logic last = 1'bz);
    int         n0, w0, o0;
    logic [7:0] wdata0, got;
    n0 = n_rd;
    w0 = n_wr;
    o0 = n_oe;
    wdata0 = req_wdata;
    rdv = d;
    for (int b = 0; b <= 18; b++) begin
      bit_rise(rd_bit(b, a, last), b, 1'b1);
      chk($sformatf("read: sio_oe at bit %0d", b), 8'(h_oe), 8'(b >= 10 && b <= 17));
      if (b >= 10 && b <= 17) got = {got[6:0], h_out};
      else chk($sformatf("read: sio_out at bit %0d", b), 8'(h_out), 8'h00);
      #2;
      if (b == 6) chk("read: rd_req_tog old after bit 6", 8'(rd_req_tog), 8'(x_rd));
      if (b == 7) begin
        x_rd = ~x_rd;
        chk("read: rd_req_tog changes at bit 7", 8'(rd_req_tog), 8'(x_rd));
      end
      if (b >= 7) chk("read: req_addr from bit 7 on", 8'(req_addr), 8'(a));
      bit_fall_after2(b, 1'b1);
    end
    chk("read: byte received by the host", got, d);
    chk("read: req_wdata unchanged", req_wdata, wdata0);
    chk("read: number of rd_req_tog changes", 8'(n_rd - n0), 8'h01);
    chk("read: number of wr_req_tog changes", 8'(n_wr - w0), 8'h00);
    chk("read: number of bits driven", 8'(n_oe - o0), 8'h08);
  endtask

  task automatic do_frame(input bit rd, input logic [5:0] a, input logic [7:0] d,
                          input logic last = 1'b1);
    if (rd) do_read(a, d, last);
    else    do_write(a, d, last);
  endtask

  // First n bits of a frame, checked by the model only.
  task automatic partial(input bit rd, input logic [5:0] a, input logic [7:0] d, input int n);
    rdv = d;
    for (int b = 0; b < n; b++)
      send_bit(rd ? rd_bit(b, a, 1'b1) : wr_bit(b, a, d, 1'b1), b, rd);
  endtask

  task automatic chk_all_zero(input string why);
    chk({"wr_req_tog ", why}, 8'(wr_req_tog), 8'h00);
    chk({"rd_req_tog ", why}, 8'(rd_req_tog), 8'h00);
    chk({"req_addr ",   why}, 8'(req_addr),   8'h00);
    chk({"req_wdata ",  why}, req_wdata,      8'h00);
    chk({"sio_oe ",     why}, 8'(sio_oe),     8'h00);
    chk({"sio_out ",    why}, 8'(sio_out),    8'h00);
  endtask

  // Reset at the current time and cfg_sck level. Ends with cfg_sck = 0.
  task automatic do_reset(input bit clocks = 1'b0);
    rst_n = 1'b0;
    #1;
    chk_all_zero("at reset, no clock");
    compare_model();
    x_wr = 1'b0;
    x_rd = 1'b0;
    #10;
    cfg_sck = 1'b0;
    #10;
    if (clocks) begin             // zeros clocked in during reset must not start a frame
      sio_in  = 1'b0;
      rd_data = 8'hFF;
      repeat (3) begin
        #20 cfg_sck = 1'b1;
        #20 cfg_sck = 1'b0;
      end
      #10;
    end
    chk_all_zero("during reset");
    rst_n = 1'b1;
    #5;
    chk_all_zero("after reset release");
  endtask

  // ---------------------------------------------------------------- tests
  task automatic t_power_on_reset();
    start_test("reset values before any clock");
    sio_in  = 1'b0;
    rd_data = 8'hFF;
    #20;
    do_reset();
    #200;
    chk_all_zero("long after reset, still no clock");
    sio_in = 1'b1;
    ones(5);
    chk_all_zero("after idle clocks");
  endtask

  // Bit streams and results copied from spec sections 6.3 and 7.2; leftmost = bit 0.
  task automatic t_spec_examples();
    logic [0:16] w;
    logic [0:18] r, oe, dat;
    logic [5:0]  wa [0:7];
    logic [7:0]  wd [0:7];
    start_test("examples of the spec, bit by bit");
    w   = 17'b0_0_001010_00000110_1;
    r   = 19'b0_1_011111_zz_10100001_1;
    oe  = 19'b0_0_000000_00_11111111_0;    // at the rising edge of the bit
    dat = 19'b0_0_000000_00_10100001_0;
    wa  = '{6'h00, 6'h00, 6'h00, 6'h00, 6'h01, 6'h02, 6'h05, 6'h0A};   // after bits 0 to 7
    wd  = '{8'h00, 8'h00, 8'h00, 8'h00, 8'h00, 8'h01, 8'h03, 8'h06};   // after bits 8 to 15
    #20;
    do_reset();
    rdm = R_STABLE;
    rdv = 8'hA1;
    // Two rounds: toggles go 0->1, then 1->0.
    for (int n = 0; n < 2; n++) begin
      for (int b = 0; b <= 16; b++) begin
        bit_rise(w[b], b, 1'b0);
        #2;
        if (n == 0 && b <= 7) chk("example write: req_addr shifting", 8'(req_addr), 8'(wa[b]));
        if (n == 0 && b >= 8 && b <= 15) chk("example write: req_wdata shifting", req_wdata, wd[b-8]);
        chk("example write: wr_req_tog", 8'(wr_req_tog), (n == 0) ? 8'(b == 16) : 8'(b != 16));
        chk("example write: rd_req_tog", 8'(rd_req_tog), 8'(n == 1));
        bit_fall_after2(b, 1'b0);
      end
      chk("example write: req_addr", 8'(req_addr), 8'h0A);
      chk("example write: req_wdata", req_wdata, 8'h06);
      for (int b = 0; b <= 18; b++) begin
        // From bit 10 on the shared line carries what the chip drives.
        bit_rise((r[b] === 1'bz) ? 1'bx : r[b], b, 1'b1);
        chk($sformatf("example read: sio_oe at bit %0d", b), 8'(h_oe), 8'(oe[b]));
        chk($sformatf("example read: sio_out at bit %0d", b), 8'(h_out), 8'(dat[b]));
        #2;
        chk("example read: rd_req_tog", 8'(rd_req_tog), (n == 0) ? 8'(b >= 7) : 8'(b < 7));
        chk("example read: wr_req_tog", 8'(wr_req_tog), 8'(n == 0));
        bit_fall_after2(b, 1'b1);
      end
      chk("example read: req_addr", 8'(req_addr), 8'h1F);
      chk("example read: req_wdata still from the write", req_wdata, 8'h06);
    end
    rdm = R_X;
  endtask

  // Set values from reset, from the opposite value, and twice in a row.
  task automatic t_set();
    start_test("set values");
    #20;
    do_reset();
    do_write(SA, SD);
    do_read (SA, SD);
    do_write(~SA, ~SD);
    do_read (~SA, ~SD);
    do_write(SA, SD);
    do_read (SA, SD);
    do_write(SA, SD);
    do_read (SA, SD);
    do_write(SA, ~SD);
    do_read (SA, ~SD);
    do_write(~SA, SD);
    do_read (~SA, SD);
  endtask

  // Finds swapped, shifted and reversed bits, which min/max cannot.
  task automatic t_patterns();
    start_test("walking and asymmetric patterns");
    do_write(6'h0A, 8'h06);
    do_read (6'h1F, 8'hA1);
    for (int i = 0; i < 6; i++) begin
      do_write(6'(1 << i), SD);
      do_read (6'(1 << i), SD);
      do_write(~6'(1 << i), SD);
      do_read (~6'(1 << i), SD);
    end
    for (int i = 0; i < 8; i++) begin
      do_write(SA, 8'(1 << i));
      do_read (SA, 8'(1 << i));
      do_write(SA, ~8'(1 << i));
      do_read (SA, ~8'(1 << i));
    end
    start_test("all addresses and all data values");
    for (int i = 0; i < 256; i++) begin
      do_write(6'(i), 8'(i));
      do_read (6'(255 - i), 8'(i));
    end
  endtask

  task automatic t_stop_zero();
    start_test("write with STOP = 0 is discarded, bit 16 is not START");
    for (int n = 0; n < 2; n++) begin             // both levels of wr_req_tog
      do_write(SA, SD, 1'b0);
      ones(20);                                   // a false START would show as a read here
      chk("discarded write: wr_req_tog", 8'(wr_req_tog), 8'(x_wr));
      chk("discarded write: rd_req_tog", 8'(rd_req_tog), 8'(x_rd));
      chk("discarded write leaves its address", 8'(req_addr), 8'(SA));
      chk("discarded write leaves its data", req_wdata, SD);
      do_write(6'h0A, 8'h06, 1'b0);
      do_write(6'h15, 8'h9C, 1'b0);
      do_read (6'h1F, 8'hA1);
      do_write(~SA, ~SD, 1'b0);
      do_write(SA, SD, 1'b1);
    end
  endtask

  task automatic t_bit18_zero();
    start_test("read with bit 18 = 0, not taken as START");
    for (int n = 0; n < 2; n++) begin
      do_read (SA, SD, 1'b0);
      ones(20);
      chk("bit 18 = 0: rd_req_tog", 8'(rd_req_tog), 8'(x_rd));
      chk("bit 18 = 0: req_addr", 8'(req_addr), 8'(SA));
      do_read (6'h1F, 8'hA1, 1'b0);
      do_read (6'h2C, 8'h35, 1'b0);
      do_write(6'h0A, 8'h06);
      do_read (SA, SD, 1'b0);
    end
  endtask

  task automatic t_order();
    int gaps [0:4];
    gaps = '{0, 1, 2, 3, 25};
    start_test("WW, WR, RW, RR; back-to-back and with idle ones; both last-bit values");
    for (int g = 0; g < 5; g++)
      for (int o = 0; o < 4; o++)
        for (int l = 0; l < 4; l++) begin
          do_frame(o[1], SA, SD, l[1]);
          ones(gaps[g]);
          do_frame(o[0], ~SA, ~SD, l[0]);
          ones(gaps[g]);
          do_frame(o[1], 6'h0A, 8'h06, l[1]);
          ones(gaps[g]);
          do_frame(o[0], 6'h1F, 8'hA1, l[0]);
          ones(gaps[g]);
        end
  endtask

  task automatic t_ignored_inputs();
    start_test("sio_in ignored in bits 8-18 of a read; rd_data sampled only in its window");
    for (int f = 0; f < 5; f++)
      for (int m = 0; m < 6; m++) begin
        fill = fill_t'(f);
        rdm  = rdm_t'(m);
        do_read (SA, SD);
        do_read (6'h1F, 8'hA1);
        do_write(6'h0A, 8'h06);
        do_read (~SA, ~SD);
        do_read (6'h26, 8'h35);
        ones(2);
      end
    start_test("sio_in right only around the rising edge");
    tight = 1'b1;
    for (int n = 0; n < 2; n++) begin
      do_write(SA, SD);
      do_read (SA, SD, 1'b1);
      do_write(~SA, ~SD, 1'b0);
      ones(3);
      do_write(6'h0A, 8'h06);
      do_read (6'h1F, 8'hA1, 1'b0);
      ones(3);
    end
    tight = 1'b0;
    fill  = F_X;
    rdm   = R_X;
  endtask

  task automatic t_pause();
    start_test("cfg_sck pause at both levels in every bit");
    for (int rd = 0; rd < 2; rd++)
      for (int b = 0; b < (rd ? 19 : 17); b++)
        for (int l = 0; l < 2; l++) begin
          pause_lvl = 1'(l);
          pause_bit = b;
          do_frame(1'(rd), SA, SD);
          pause_bit = b;
          do_frame(1'(rd), rd ? 6'h1F : 6'h0A, rd ? 8'hA1 : 8'h06);
          pause_bit = -1;
          do_frame(1'(!rd), ~SA, ~SD);
        end
    // Pause while idle.
    for (int l = 0; l < 2; l++) begin
      pause_lvl = 1'(l);
      pause_bit = 0;
      ones(2);
      pause_bit = -1;
      do_write(6'h0A, 8'h06);
    end
  endtask

  // Reset in every bit, at both levels of cfg_sck, starting with both toggles at 1.
  task automatic t_async_reset();
    logic [5:0] a;
    logic [7:0] d;
    start_test("asynchronous reset in every bit of both frame types");
    for (int rd = 0; rd < 2; rd++)
      for (int b = 0; b < (rd ? 19 : 17); b++)
        for (int l = 0; l < 2; l++)
          for (int p = 0; p < 2; p++) begin
            a = p ? 6'h2D : SA;
            d = p ? 8'hB3 : SD;
            if (!x_wr) do_write(6'h3F, 8'hFF);
            if (!x_rd) do_read (6'h3F, 8'hFF);
            chk("wr_req_tog is 1 before reset", 8'(wr_req_tog), 8'h01);
            chk("rd_req_tog is 1 before reset", 8'(rd_req_tog), 8'h01);
            partial(1'(rd), a, d, b);
            bit_rise(rd ? rd_bit(b, a, 1'b1) : wr_bit(b, a, d, 1'b1), b, 1'(rd));
            if (l == 0) bit_fall(b, 1'(rd));
            #7;
            if (rd == 1)
              chk($sformatf("sio_oe just before reset, bit %0d, sck=%0d", b, l), 8'(sio_oe),
                  8'(l ? (b >= 10 && b <= 17) : (b >= 9 && b <= 16)));
            do_reset(1'(p));
            // The next 0 is a START: go on at once with a full frame.
            if (b[0] ^ l[0]) begin
              do_write(6'h0A, 8'h06);
              do_read (6'h1F, 8'hA1);
            end else begin
              do_read (6'h1F, 8'hA1);
              do_write(6'h0A, 8'h06);
            end
            chk("first write after reset sets wr_req_tog", 8'(wr_req_tog), 8'h01);
            chk("first read after reset sets rd_req_tog", 8'(rd_req_tog), 8'h01);
          end
  endtask

  // Cut a frame after k bits, then send ones. What happens is worked out from section 6.4.
  task automatic t_recovery();
    int         w0, r0, o0, len;
    bit         as_read;
    logic [5:0] a, xa;
    logic [7:0] d, xd;
    start_test("recovery with 20 (and 18) ones from every position");
    for (int n1 = 18; n1 <= 20; n1 += 2)
      for (int rd = 0; rd < 2; rd++) begin
        len = rd ? 19 : 17;
        for (int k = 0; k <= len; k++)
          for (int p = 0; p < 2; p++) begin
            a = p ? 6'h0A : SA;
            d = p ? 8'h46 : SD;
            do_write(6'h15, 8'h2C);
            partial(1'(rd), a, d, k);
            if (rd ? (k >= 8) : 1'b0) x_rd = ~x_rd;
            if (!rd && k == 17) x_wr = ~x_wr;
            w0 = n_wr; r0 = n_rd; o0 = n_oe;
            as_read = (k > 0) && (rd || k == 1);  // a lone START followed by ones is a read
            // Bits not sent are filled with ones.
            xa = 6'h15;
            xd = 8'h2C;
            if (k > 0) for (int i = 0; i < 6; i++) xa[5 - i] = (i + 2 < k) ? a[5 - i] : 1'b1;
            if (k > 1 && !rd) for (int i = 0; i < 8; i++) xd[7 - i] = (i + 8 < k) ? d[7 - i] : 1'b1;
            ones(n1);
            #2;
            chk($sformatf("recovery rd=%0d k=%0d: false reads", rd, k), 8'(n_rd - r0),
                8'(as_read && k <= 7));
            chk($sformatf("recovery rd=%0d k=%0d: false writes", rd, k), 8'(n_wr - w0),
                8'(!rd && k >= 2 && k <= 16));
            chk($sformatf("recovery rd=%0d k=%0d: clocks driven", rd, k), 8'(n_oe - o0),
                !as_read ? 8'd0 : (k <= 10) ? 8'd8 : (k >= 18) ? 8'd0 : 8'(18 - k));
            chk($sformatf("recovery rd=%0d k=%0d: req_addr", rd, k), 8'(req_addr), 8'(xa));
            chk($sformatf("recovery rd=%0d k=%0d: req_wdata", rd, k), req_wdata, xd);
            chk("recovery: line released", 8'(sio_oe), 8'h00);
            if (as_read && k <= 7) x_rd = ~x_rd;
            if (!rd && k >= 2 && k <= 16) x_wr = ~x_wr;
            do_frame(k[0], 6'h1F, 8'hA1);
            do_frame(!k[0], 6'h0A, 8'h06);
          end
      end
  endtask

  // Section 7.1: from an unused cnt value the next rising edge sets cnt to 0 and changes nothing
  // else. This is the only test that uses names inside the RTL; `cnt` is named in the spec.
  task automatic t_illegal_states();
    start_test("unused counter values return to idle");
    for (int rd = 0; rd < 2; rd++)
      for (int c = (rd ? 19 : 17); c < 32; c++)
        for (int v = 0; v < 2; v++) begin
          do_frame(1'(rd), SA, SD);               // leaves is_read = rd
          rdv = 8'hFF;
          // Set after a rising edge, so the falling-edge flops see it too.
          bit_rise(1'b1);
          #3;
          dut.cnt   = 5'(c);
          m_illegal = 1'b1;
          bit_fall();
          send_bit(1'(v));                        // cnt -> 0; a 0 here is not a START
          #2;
          chk("unused cnt: sio_oe", 8'(sio_oe), 8'h00);
          chk("unused cnt: wr_req_tog", 8'(wr_req_tog), 8'(x_wr));
          chk("unused cnt: rd_req_tog", 8'(rd_req_tog), 8'(x_rd));
          chk("unused cnt: req_addr", 8'(req_addr), 8'(SA));
          do_frame(c[0], 6'h1F, 8'hA1);
        end
  endtask

  task automatic t_random();
    logic [31:0] r;
    start_test("random frames, timing, pauses and resets");
    rnd_time = 1'b1;
    repeat (RANDOM_FRAMES) begin
      r = $urandom();
      fill      = fill_t'($urandom_range(0, 4));
      rdm       = rdm_t'($urandom_range(0, 5));
      tight     = (r[1:0] == 2'd0);
      pause_lvl = r[2];
      pause_bit = (r[5:3] == 3'd0) ? int'($urandom_range(0, 18)) : -1;
      do_frame(r[6], r[12:7], r[20:13], (r[22:21] != 2'd0));
      pause_bit = -1;
      if (r[23]) ones($urandom_range(1, 6));
      if (r[28:24] == 5'd0) begin
        partial(r[29], r[12:7], r[20:13], $urandom_range(0, 17));
        #5;
        do_reset(r[30]);
      end
    end
    fill  = F_X;
    tight = 1'b0;
    // No frame structure at all; judged only by the model and the monitors.
    start_test("random bit stream against the model");
    rdm = R_RANDOM;
    for (int i = 0; i < RANDOM_BITS; i++) begin
      rdv = 8'($urandom());
      send_bit(1'($urandom()));
    end
    rnd_time = 1'b0;
    t_lo = 50;
    t_hi = 50;
    rdm  = R_X;
    ones(20);
    x_wr = m_wr_tog;
    x_rd = m_rd_tog;
    do_write(6'h0A, 8'h06);
    do_read (6'h1F, 8'hA1);
  endtask

  // ---------------------------------------------------------------- main
  bit finished = 1'b0;

  task automatic finish_test();
    if (!finished) begin
      finished = 1'b1;
      $display("INFO  set=%s checks=%0d errors=%0d", set_name, checks, errors);
      if (errors == 0) $display("TEST PASSED");
      else             $display("TEST FAILED (%0d errors)", errors);
      $finish;
    end
  endtask

  initial begin
    $timeformat(-9, 1, " ns", 0);
    if (!$value$plusargs("SET=%s", set_name)) set_name = "(none)";
    if (set_name == "min") begin
      SA = 6'h00; SD = 8'h00;
    end else if (set_name == "max") begin
      SA = 6'h3F; SD = 8'hFF;
    end else begin
      $display("ERROR use +SET=min or +SET=max, got '%s'", set_name);
      errors++;
      finish_test();
    end
    if ($test$plusargs("VCD")) begin
      $dumpfile({"cfg_if_", set_name, ".vcd"});
      $dumpvars(0, tb_cfg_if);
    end

    if (!finished) begin
      t_power_on_reset();
      t_spec_examples();
      t_set();
      t_patterns();
      t_stop_zero();
      t_bit18_zero();
      t_order();
      t_ignored_inputs();
      t_pause();
      t_async_reset();
      t_recovery();
      t_illegal_states();
      t_random();
      #100;
      $display("INFO  toggles: wr 0->1 %0d, 1->0 %0d; rd 0->1 %0d, 1->0 %0d",
               n_wr_up, n_wr_dn, n_rd_up, n_rd_dn);
      chk("both directions of both toggles were seen",
          8'(n_wr_up > 0 && n_wr_dn > 0 && n_rd_up > 0 && n_rd_dn > 0), 8'h01);
      finish_test();
    end
  end

  initial begin
    #(TIMEOUT);
    if (!finished) begin
      errors++;
      $display("ERROR t=%0t [%s] watchdog timeout", $time, test_name);
      finish_test();
    end
  end

endmodule
