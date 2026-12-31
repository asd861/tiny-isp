// SPDX-License-Identifier: Apache-2.0
// Two adjacent clock samples, arbitrary defined starting state and inputs.
// Reset held released.
`default_nettype none
module otu_stream_check (
    input wire clk, rst_n, ready, href, vsync, pclk, gray,
    input wire [3:0] nib,
    input wire [4:0] config_bits,
    input wire [7:0] width,
    output wire bad
);
    wire valid, last;
    wire [15:0] data;
    wire [1:0] user;
    otu dut (
        .clk(clk), .rst_n(rst_n),
        .pix_in(nib), .cam_href(href), .cam_vsync(vsync), .cam_pclk(pclk),
        .cfg_cam_if(config_bits), .cfg_fmt_gray8(gray),
        .m_axis_tdata(data), .m_axis_tvalid(valid), .m_axis_tready(ready),
        .m_axis_tuser(user), .m_axis_tlast(last), .cfg_frame_w_div4(width),
        .cfg_motion_thresh(8'd16), .cfg_frame_h_div4(8'd1), .motion_hit()
    );
    reg held;
    reg [18:0] previous;
    always @(posedge clk) begin
        held <= valid && !ready;
        previous <= {user,last,data};
    end
    wire lost = held && (!valid || previous != {user,last,data});
    assign bad = lost || user[1];
endmodule
`default_nettype wire
