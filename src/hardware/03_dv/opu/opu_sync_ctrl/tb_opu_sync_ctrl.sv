`timescale 1ns/1ps
module tb_opu_sync_ctrl;
    wire clk;
    wire [127:0] stim, actual;
    wire [3:0] pix, oe;
    wire valid, sof, done;
    vector_driver #(.NAME("opu_sync_ctrl")) driver(.clk(clk), .stim(stim), .actual(actual));
    opu_sync_ctrl dut(
        .clk(clk), .rst_n(stim[16]), .run(stim[15]), .cfg_frame_h_div4(stim[14:7]),
        .nib_valid(stim[6]), .nib_sof(stim[5]), .nib_eol(stim[4]), .nib_data(stim[3:0]),
        .pix_out(pix), .out_valid(valid), .out_sof(sof), .uio_oe(oe), .opu_frame_done(done)
    );
    assign actual = {117'd0, done, oe, sof, valid, pix};
endmodule
