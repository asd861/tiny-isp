# opu_top

产品 OPU 的结构封装。仅实例化 `opu_test_pat`、`opu_stream_pack` 和 `opu_sync_ctrl`，输出侧保留四根只读测试观察线及独立的 `opu_frame_done`。选源发生在打包器内。顶层不推断状态或数据缓存。

片级负责 `run`、隔离、外部输入停流和对 3A 输入的切换。观察方仅可在 `pat_valid && pat_ready` 采纳标志。测试时送到 3A 的 `LEFT_RAW` 需要固定为 1，正常打包链路中的彩条 `LEFT_RAW` 固定为 0。连接及联调条件见 `src/hardware/00_spec/opu/opu_top.md`。

RTL 编译顺序见 `src/hardware/01_rtl/filelist.f`。测试源至打包器有 ready 反馈，打包器至同步控制器每个有效拍必须发送，外部没有 ready。
