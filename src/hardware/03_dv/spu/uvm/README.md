# SPU UVM 验证环境

对完整的 `spu` 顶层做 UVM 仿真。验证目标和结构见 [doc/dv.md](doc/dv.md)，测试点见 [doc/testplan.md](doc/testplan.md)，进度见 [doc/checklist.md](doc/checklist.md)。

## 运行

仿真器为 Synopsys VCS Y-2026.03，UVM 1.2。在同一个 shell 里先加载再运行（`ml` 后面不要接管道）：

```sh
cd src/hardware/03_dv/spu/uvm
ml vcs/Y-2026.03
./run.py smoke                      # 7 个测试，约半分钟
./run.py run random --seed 7        # 单个测试，可写 random 或 spu_random_test
./run.py regress --seeds 5          # 全部测试 × 5 个种子，合并覆盖率
./run.py regress --xprop --seeds 2  # X 传播回归
./run.py faults                     # 注入 16 种错误，每种都必须被报出来
./run.py lint                       # 测试平台 lint
/usr/bin/python3 -B gen/test_models.py   # 参考模型对照规格
```

源文件更新后会自动重新编译。有任何一次仿真失败，退出码就不是 0。最多同时跑 8 个仿真。

`./run.py alt` 用 Verilator 5.054 以上版本跑同一组 smoke，还需要 z3、GCC 10 以上和 `UVM_HOME`，说明在 [alt_sim.py](alt_sim.py)。

## 自动回归

- **每次 push**：GitHub 用 Verilator 跑 smoke，见 `.github/workflows/spu_uvm.yaml`。第一次要编译 Verilator，之后用缓存。
- **每晚**：在学校服务器上运行 `./nightly.sh`。它在 `origin/main` 的干净副本上跑完整回归，每天用新种子，结果在 `~/tiny-isp-nightly/`。登录票据约 14 小时过期，下班前先执行 `/usr/bin/kinit`，过期时当晚记为 NOT RUN。试跑用 `SEEDS=2 ./nightly.sh`。

## 结果在哪里

都在 `work/`，不进 git：

| 路径 | 内容 |
|---|---|
| `work/results_regress.md` | 每个测试通过几个种子 |
| `work/runs/<测试>_s<种子>/sim.log` | 仿真日志，最后一行是 `SPU_RESULT PASSED` 或 `FAILED` |
| `work/cov_report/dashboard.txt` | 合并后的覆盖率 |
| `work/cov_report/grpinfo.txt` | 每个 covergroup 缺哪些 bin |

`regress`（不带 `--xprop`）会先清空 `work/runs/`。

## 一次失败怎么查

像素不一致时，日志直接写出帧号、坐标和**最先出错的一级**，例如：

```text
[PIXEL] frame 31 x=1 y=0 (pixel 3889): stage L_WB got 01002 expected 01022, stage input 00881, first wrong stage L_WB
```

19 位字从高到低是 `{EOL, LEFT_RAW, SOF, RGB565}`。用同一个测试名和种子重跑即可复现。`work/runs/<名字>/scen.txt` 每行一帧，字段顺序见 `gen/scenario.py` 的 `_add`。

`[ENV]` 开头的错误表示测试平台自己违反了规格对激励的要求，不是 DUT 的问题。

## 目录

| 目录 | 内容 |
|---|---|
| `gen/` | Python：每个测试的图像、配置和期望值。`models.py` 是 Gamma 和锐化的参考模型，`spec_tables.py` 是从规格手抄的数值 |
| `tb/` | 顶层、接口、bind、错误注入 |
| `env/` | agent、monitor、scoreboard、覆盖率 |
| `seq/` | 播放一份场景的 virtual sequence，以及时序设置 |
| `tests/` | 每个测试点一个测试 |
| `sva/` | 断言和 lint waiver |

## 新增一个测试

1. 在 `gen/gen.py` 写 `tc_<名字>`，决定图像和配置。
2. 在 `tests/spu_tests.svh` 加一行 `` `SPU_TEST(spu_<名字>_test, <时序>) // TP_xxx ``。
3. `./run.py run <名字>`。
