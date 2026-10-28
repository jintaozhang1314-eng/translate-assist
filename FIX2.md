# 修复2：翻译覆盖漏节点（很多文本没翻译到）

## 根因

`TextRegion.select` 和 `ScreenTextService.collectNodes` 的过滤条件叠加过严，把正常文本节点误伤了：

1. **面积过滤太狠**：`clipped.area() > screenW*screenH/3` 就丢弃。长段落/列表项/卡片的 `bounds` 常被无障碍算得很大，正常文本被跳过；
2. **去重叠误删**：按面积小优先 + 重叠即丢弃，相邻/嵌套节点被误删；
3. **40 节点上限**：屏幕几十个节点，超出截断；
4. **漏 contentDescription**：`collectNodes` 只取 `node.getText()`，图标按钮/图片的 `contentDescription` 文本被漏掉。

## 修复

1. **面积阈值放宽**：`area() > screenW*screenH/3` 改成 `> (screenW*screenH)*3/4`（只跳过接近全屏的容器，如 ScrollView/根节点）；
2. **去重叠改成「叶子优先」**：优先保留"自身有 text 且没有 text 子节点"的叶子节点，其次才按面积；重叠时保留叶子节点，丢弃其祖先容器，而不是纯面积排序；
3. **节点上限提到 80**（`result.size()<80`），总长上限保持 12000 字符或提到 16000；
4. **collectNodes 补 contentDescription**：`getText()` 为空时取 `getContentDescription()` 兜底（与 readCurrentScreen 一致）。

## 验收

- Upwork 页面点翻译，长段落、卡片、列表项、带说明文字的按钮都能被覆盖；
- 仍不翻译：纯数字/单字母/URL/已含中文的节点；
- 不整屏报错、不崩溃。
