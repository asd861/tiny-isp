# OTU camera front end

[otu.v](otu.v) connects one [DVP receiver](otu_dvp_rx/) and one [motion guard](otu_motion_guard/). It contains no additional logic. The five camera configuration bits arrive as `cfg_cam_if[4:0]`. The guard snoops the same data, markers and handshake that leave the receiver. The system drives `m_axis_tready` even when the ISP is off.

The receiver appends `cfg_frame_w_div4[7:0]` to the upstream interface for end-of-line detection. The guard already takes that input. The top reuses it. See the [port and wiring table](../../00_spec/otu/otu.md), [file list](../filelist.f) and [verification guide](../../03_dv/otu/README.md).
