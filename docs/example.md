# Markdown 语法示例

> 用途：演示本目录文档中常用的 Markdown 写法，可直接复制结构到新文档。
> 参考风格：[`rebrand-plan.md`](./rebrand-plan.md) ｜ [`rebrand-plan-web.md`](./rebrand-plan-web.md)

---

## 一、标题层级

`#` 到 `######` 共六级。文档通常只用到前三级的组合：

- `#` 文档标题（每篇仅一个）
- `##` 一级章节，如「一、进度总览」
- `###` 二级小节，如「2.1 入口与 SEO」

## 二、文本强调

- **粗体** 用于关键结论或字段名。
- *斜体* 用于术语首次出现。
- ~~删除线~~ 用于标记已废弃的写法。
- `行内代码` 用于文件名、命令、配置项、标识符。
- 转义特殊字符：\* 不解析为斜体 \*。

## 三、列表

无序列表：

- 顶层条目
  - 嵌套条目（缩进两空格）
- 另一个顶层条目

有序列表：

1. 第一步
2. 第二步
   1. 子步骤
3. 第三步

任务列表：

- [x] 已完成事项
- [ ] 未完成事项

## 四、链接与图片

- 行内链接：[OpenMuse 官网](https://openmuse.io)
- 相对路径链接（本目录内互引）：[品牌化方案](./rebrand-plan.md)
- 锚点链接：[回到标题层级](#一标题层级)
- 图片：`![替代文本](./assets/logo.png)`

## 五、代码

行内代码：`pnpm lint`

围栏代码块（务必带语言标注，便于高亮）：

```yaml
display:
  en: OpenMuse
  zh: 思构
```

```bash
python frontend/client/scripts/apply-brand.py
```

```ts
export const brand = {
  name: 'OpenMuse',
  scheme: 'openmuse',
} as const;
```

## 六、表格

进度表建议带状态图例：✅ 已完成 ｜ 🔄 进行中 ｜ ⬜ 未开始 ｜ ⏸️ 等待外部输入

| 阶段 | 状态 | 备注 |
|---|---|---|
| W1 品牌配置层 | ✅ | `brand/config.yaml` |
| W2 文档元数据 | ✅ | `index.html` + `public/` |
| W7 品牌色 | ⏸️ | 与官网同一份 |

对齐写法（左/中/右）：

| 字段 | 值 | 说明 |
|:---|:---:|---:|
| name | `OpenMuse` | 英文名 |
| zh | `思构` | 中文名 |

## 七、引用与提示

> 单层引用用于补充范围说明，例如「范围：**仅** `frontend/client`」。

> 引用内也可嵌套列表：
> - 不改 Bundle ID
> - 不改 DSH pluginId

## 八、分隔线

三个及以上连字符单独成行：

---

## 九、折叠区块（GitHub 风格）

<details>
<summary>点击展开：完整命令</summary>

```bash
pnpm install
pnpm lint
```

</details>

## 十、脚注与定义

- 脚注：AppFlowy 上游仓库[^upstream]
- 缩写：HTML 规范见 [MDN](https://developer.mozilla.org/)

[^upstream]: 指 `appflowy_flutter` 目录及其 Dart 包，重命名不在本方案范围内。

## 十一、本目录约定

1. 文件名用小写短横线：`rebrand-plan-web.md`。
2. 每篇文档开头用引用块写明**范围**与**状态图例**。
3. 内部互引用相对路径，跨仓库引用要注明「应提交到哪个仓库」。
4. 表格优先于长段落罗列，便于比对进度。
