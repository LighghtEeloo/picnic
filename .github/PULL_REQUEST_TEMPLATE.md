## 变更说明

- 说明解决了什么问题或新增了什么能力。
- 若涉及交互或产品行为调整，请同步更新 [DESIGN.md](DESIGN.md)、[IMPLEMENTATION.md](IMPLEMENTATION.md) 与 [README.md](README.md)。

## 验证清单

- [ ] `swift test` 离线测试全部通过（未设置 `PICNIC_TEST_SAMPLE`）
- [ ] `./build.sh` 构建成功且 `codesign --verify --deep --strict --verbose=2 .build/Picnic.app` 通过
- [ ] 如涉及界面变更，已用 `PICNIC_RENDER=1 swift test --filter exampleWindow` 检查渲染结果
