# 稻米余额读取审计（2026-11-12）

测试站已切换到 Point。日常个人、节点余额必须读取该所有者的稻米默认账户；不能读取 users/nodes 的旧余额，也不能将同资产多个账户结果按所有者覆盖成任意钱包。

本次覆盖以下入口：

- 管理后台用户余额：Admin.UserJSON → Grains.balances → WalletAccounts.fetch。
- 管理后台节点可用/冻结余额：Admin.NodeJSON → Grains.balances。
- 用户名下节点余额合计：Community.node_grain_balances → 各节点默认账户。
- 节点列表负责人批量余额：NodeJSON.owner_balances → 默认账户映射限定。
- 个人页、任务和活动调用的 Grains.balances：默认账户解析，避免多钱包查询结果不唯一。
- 稻米发行总量：切换后读取 point_issuers.issued。
- 稻米对账：切换后汇总全部非系统 Point 账户，并结合 Point 分录及供应量对账；财务对账不能仅统计默认账户而忽略商家钱包负债。

以下旧字段引用有明确兼容边界，继续保留：

- Grains 和 Admin.Grants 的 legacy_* 资金操作：只有 LegacyCutover.point_id 为 nil 才执行；切换后通过 Point 路径处理。
- Community.node_grain_balances 和 NodeJSON.owner_balances 的 nil 分支：未迁移数据库继续使用旧余额。
- LegacySnapshot：首次迁移的余额输入，不能改成从 Point 读取，否则可能重复导入或丢失期初。
- LegacyCutover：切换校验、回退及旧账本保护，需访问旧字段。
- User/Node schema：为兼容和迁移保留字段，不作为已切换环境的实时余额来源。

回归测试覆盖旧字段为零、Point 默认个人余额 666、商家余额 999 和节点可用 123/冻结 7 的场景。负责人批量结果应为 666，不能被商家钱包覆盖。
