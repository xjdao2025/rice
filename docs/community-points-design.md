# 社区积分、多账户与应用支付完整方案

更新日期为 2026-11-12，已补齐多签执行、收银台账户范围、授权失效、故障恢复和额度边界的评审意见。本轮还补齐流程图评审及多积分创建、应用支持标准。本文件是下一阶段的完整设计，供确认后实施。多账户、账户应用授权和商家主动付款尚未按本方案开发。当前已上线接口以 [第三方支付集成指南](../developer/point-integration/README.md)和对应 OpenAPI 为准。

本方案支持同一个用户在同一种积分下创建多个独立账户。Account 同时作为个人钱包或商家收付款钱包；应用通过明确的账户授权接入支付。交易保留可选的应用来源，不新增 Merchant 实体或重复的 merchant_id。

## 一、当前基础与目标

当前 Rice 已具备 Point 资产、账户、余额、交易、分录、多收款人明细、冻结、发行、多签及托管收银台。xjdao.net 测试站已完成稻米账本切换，前端可展示多种积分余额、累计获得、送积分、接收码和交易记录。开发者可以为自己的个人收款钱包注册应用，查看或重置加密保存的应用密钥。

当前账户仍受 `(point_id, owner_type, owner_id)` 唯一约束限制。同一用户可以拥有不同积分的钱包，但每种积分只有一个个人账户。当前支付应用也只绑定一种积分和一个收款账户。

下一阶段目标如下。

1. 同一用户、同一种积分拥有多个账户，各账户余额、冻结、收款码及记录独立。
2. 保留默认个人账户，使既有 handle、DID、个人页和业务流程继续得到明确的账户。
3. 商家钱包由 Account 表达，可授权一个或多个应用使用。
4. 应用支持多账户授权、有效期、暂停及密钥撤销，收款与付款权限分别授予。
5. 支持用户向商家付款、用户点对点支付、同一用户账户间划转，以及商家通过应用向用户付款。
6. 记账统一进入 Point 核心，保持原子性、幂等、余额约束、备注权限和审计能力。

## 二、账户模型

### 2.1 Point 与 Account

Point 表示一种积分资产，使用稳定的 `point_id`。账户使用稳定的 `account_id`，属于一种积分和一个所有者。账户名称可以修改，不作为支付寻址依据。

| 对象 | 职责 |
| --- | --- |
| `points` | 发行社区、积分代码、资产状态 |
| `point_accounts` | 所有者、用途、显示名称、资产和账户状态 |
| `point_account_defaults` | 每个所有者、每种积分的默认个人或节点账户 |
| `point_balances` | 每个账户独立的可用余额和冻结余额 |
| `point_transactions`、`point_entries` | 已完成交易及逐账户、逐余额类别的增减分录 |
| `point_recipients` | 多收款人账户、各自金额及独立备注 |
| `point_holds` | 冻结的来源账户、初始额度、剩余额度和业务引用 |

例如一个用户持有以下账户。

| 积分 | 账户名称 | 用途 | 是否默认 |
| --- | --- | --- | --- |
| 稻米 | 我的稻米 | personal | 是 |
| 稻米 | 乡建书店 | business | 否 |
| 稻米 | 社区咖啡馆 | business | 否 |
| DEMO | 我的 DEMO | personal | 是 |
| DEMO | 乡建书店测试 | business | 否 |

两个“乡建书店”账户使用不同的积分和账户 ID。第一版不增加跨积分的经营主体聚合。

### 2.2 Account 字段与约束

保留 `point_id`、`owner_type`、`owner_id`、`status`，增加 `name`、`purpose` 和单调递增的 `spend_policy_version`。

- `owner_type` 继续采用 `user`、`node`、`system`。
- `purpose` 可为 `personal`、`business`、`treasury`、`system`。它用于展示和产品流程，不能单独授予扣款权限。
- 用户可创建同一种积分的多个账户。账户名称可以重名，确认页必须同时展示积分、所有者、账户名称和账户 ID。
- 本阶段节点和系统账户继续保留既有唯一规则；节点多钱包可在后续单独开放。
- 删除原全局所有者唯一索引，改为仅对 `node`、`system` 保留 `(point_id, owner_type, owner_id)` 唯一约束。
- 保留 `(id, point_id)` 唯一约束及现有复合外键，保证交易、冻结和明细不能跨资产串账。
- 为默认账户映射增加可引用的 `(id, point_id, owner_type, owner_id)` 唯一键。

普通账户可用余额和所有账户冻结余额不得为负。专用发行账户按现有规则允许负可用余额。商家付款与用户转账不能使用发行账户。

### 2.3 默认账户映射

`point_account_defaults` 保存 `point_id`、`owner_type`、`owner_id`、`account_id`，前三项组合唯一。复合外键必须保证默认账户属于同一个所有者和资产。系统发行账户继续通过发行配置定位。

默认账户只影响没有明确指定账户的兼容入口。它既不合并余额，也不授予应用访问其他账户的权限。

- 已有个人账户和节点账户在迁移时成为各自默认账户。
- 用户首次收到某种积分时，在同一事务中创建个人账户和默认映射。
- 在没有默认个人账户时创建商家钱包，先建立零余额的默认个人账户，再建立独立商家钱包，避免普通账号收款意外进入商业用途账户。
- 个人账户名称可修改；默认个人账户可以切换到同资产、同所有者、用途为 personal 的有效账户。
- 默认映射指向停用或禁止支出的账户时，相关操作按该账户状态拒绝，不能自动改用其他账户。
- 并发首次收款和建户使用所有者级锁、唯一约束及幂等请求，避免生成多个默认账户。

### 2.4 账户状态与归档

| 状态 | 新收款 | 支出和新增冻结 | 说明 |
| --- | --- | --- | --- |
| active | 允许 | 按权限和策略允许 | 正常使用 |
| debit_blocked | 允许 | 拒绝 | 限制资金流出 |
| disabled | 拒绝 | 拒绝 | 保留现有停用含义 |
| closed | 拒绝 | 拒绝 | 已归档，仍可查历史 |

账户归档前必须满足余额和冻结均为零、没有未完成订单、待执行付款、多签提案、未结业务冻结或有效应用授权。默认账户须先切换映射。账户使用归档状态保留审计引用。

冻结、结算和退款可能涉及已经承诺的资金。风控停用后的处理必须通过专门的运维流程授权，不能让普通支付接口绕过状态限制，也不能直接清除冻结或历史记录。第一版不支持账户所有权转让。

## 三、寻址、选择账户与兼容行为

### 3.1 明确账户寻址

新接口以 `payer_account_id` 和收款明细的 `account_id` 为支付依据。使用账户名称、handle 或 DID 搜索时，服务端解析后返回明确的账户 ID，供用户核对。

- 输入 handle 或 DID，且未指定收款账户时，解析为该用户在指定积分下的默认个人账户。
- 扫描商家钱包接收码时，使用码中明确的 `point_id` 和 `account_id`，不能重新解析到默认账户。
- 新发送页提交确认后的收款账户 ID。服务端重新检查资产、账户状态和权限，避免默认账户切换改变已经核对的收款目标。
- 收银台允许付款人从自己有权支出的同资产账户中选择。默认选个人账户，商家钱包必须由付款人明确选择。
- 同一用户不同账户间允许划转，使用普通双向分录，总供应量不变；同一个账户不能向自身付款。

### 3.2 既有入口

现有 `WalletAccounts.fetch(point_id, owner)` 和 `ensure_recipient(point_id, owner)` 改为通过默认账户映射解析，不能继续使用 `Repo.get_by(Account, point_id: ..., owner_id: ...)` 假设查询结果唯一。

既有稻米赠送、个人页、任务和活动流程在未指定账户时使用默认账户。原有支付应用继续指向原 `payee_account_id`。冻结和已经创建的订单继续使用原快照中的账户 ID。

“我的积分”按积分分组展示默认个人账户和其他账户。原有稻米卡片继续展示默认个人稻米账户。所有账户概览如展示合计，只能在同一种积分内汇总，并清楚标明包含的账户。

累计获得按账户统计真实入账，排除冻结释放和期初余额重复计算。原个人稻米账户继续合并迁移前的历史累计。账户间划转在账户记录中显示为转入和转出；用户级统计需排除同一所有者内部划转，避免累计被人为放大。

## 四、应用与账户授权

### 4.1 App 与 Grant

Payment App 表示一个网站、客户端或后台集成。开发者所有权与资金账户所有权分别管理。一个应用可授权多个账户，一个账户也可授权多个应用。

| 表 | 主要字段 |
| --- | --- |
| `point_payment_apps` | 应用 ID、开发者、名称、注册返回地址、状态、有效期、凭证摘要及加密副本 |
| `point_app_account_grants` | 应用 ID、账户 ID、权限集合、版本、状态、有效期、授权人、付款限额 |
| `point_app_usage` | 按应用、账户和 UTC 日期累计的日用量，不随授权换版重置 |

授权由账户所有者在 Rice 页面确认。应用开发者不能直接为别人的钱包建立授权。节点账户授权仍要求现有节点管理权限，并遵守节点多签策略。

当前单收款账户应用迁移时创建与原账户对应的授权和默认收款账户配置。旧凭证和应用 ID 保持有效。新的应用可以配置多个授权收款账户，不再将一种积分视为应用本身的唯一属性。

### 4.2 权限

| 权限 | 用途 | 默认 |
| --- | --- | --- |
| collect | 为指定账户创建用户确认的收款订单 | 原有应用保留 |
| read_orders | 应用基础查单能力，查询自己的支付和付款订单；历史读取不随账户授权撤销 | 原有应用保留 |
| payouts:write | 从指定授权账户向用户付款 | 关闭 |
| read_account_transactions | 查询指定账户的完整流水 | 关闭，单独确认 |

查单权限不等于读取账户余额、完整流水、用户身份或私有备注的权限。应用只能查询自己的订单，即使两个应用绑定同一收款账户。

应用授权只作用于明确的账户。账户所有者在同一积分下新建第二个账户，不会自动把它授权给原应用。应用不能修改默认个人账户映射，也不能通过省略账户字段扩大资金权限。

### 4.3 密钥与应用生命周期

沿用当前加密保存、默认隐藏、所有者可重复查看的密钥方案。应用暂停、密钥轮换和密钥撤销分别处理。

- App 状态采用 active、suspended、revoked，另有可选 `expires_at`。
- 暂停或过期后拒绝新建资金请求和未完成请求的执行，保留有效凭证对历史订单的查询。
- 撤销或轮换后的旧密钥不能调用任何接口。所有者仍可通过 Rice 登录页面管理历史记录。
- 账户授权可单独暂停、撤销或到期，不影响该应用对其他有效授权账户的操作。
- 暂停前已经完成的交易保持成功。查询、相同请求的只读重放及必要的对账不产生新支出。

第一版沿用一个应用凭证，通过授权关系控制账户和动作。后续可按需求增加同一应用的多把分权限凭证。

### 4.4 授权代次、换版与历史查询

每个 `(app_id, account_id)` 最多存在一个未撤销的授权（active 或 suspended），由部分唯一索引约束。授权撤销不可恢复，再授权必须创建新的 `grant_id`；旧请求始终绑定原 `grant_id`，不得按应用和账户查找新授权替代。授权到期不可续活原代次，重新授权也创建新 ID，并将旧授权标记为终止。

`version` 表示安全配置版本；权限、付款限额、有效期的任何修改都递增版本，使旧版本未执行订单和 payout 终止为 canceled（`grant_version_changed`）。采用这一保守规则以避免审批在不同条件下复用。应用自行重试不能换绑版本，确需付款须使用新外部订单号建单并重新审批。

暂停及恢复只改变状态和审计修订号，不改变安全版本。暂停期间保留 pending/pending_approval，恢复同一个授权后可在原期限内继续。撤销、到期及安全换版均终止旧请求，不能复活；成功交易保持成功。应用 revoked 同样不可恢复，suspended 可恢复；应用自身到期阻止写入，恢复有效期后请求仍须满足自己的期限和绑定授权。

原授权终止后，有效应用凭证仍可查询该应用自己的历史订单及按原请求只读重放；历史查单不依赖当前账户 grant 的 read_orders 权限。`read_orders` 表示应用对自有订单的基础读取能力，授权撤销收回账户操作权限，不删除已产生的订单查询权。凭证撤销或轮换后旧密钥始终返回 401。账户完整流水及私有备注不属于这一历史查询豁免。

## 五、交易归属与审计

交易的实际付款方和收款方由分录及收款明细中的账户 ID 确定，不增加 merchant_id。`source_app_id` 继续保留并接入全部应用支付记账路径。

| 字段 | 设计 |
| --- | --- |
| `source_app_id` | 可空；应用凭证或收银台订单派生的真实应用 ID |
| `channel` | 可空；新交易由服务端按入口生成，如 rice_web、hosted_checkout、app_api、business_task |
| `actor_type`、`actor_id` | 区分实际发起的 user、app、admin 或 system；应用付款不伪装为钱包所有者人工发起 |
| `reference_type`、`reference_id` | 引用支付订单、主动付款单、任务或活动 |
| `public_note`、`private_note` | 整笔交易的公开与付款方私有备注 |
| recipient 的 `note` | 每个收款项的独立备注 |

普通个人转账可以没有应用归属。应用凭证调用时，服务端必须写入真实应用 ID，调用方不能删除它来绕过停用检查，也不能传入其他应用 ID。客户端不得自行指定可信渠道或实际操作者。

如需区分同一应用的网站、小程序等业务入口，可增加经过长度校验的可选业务标签，但它是应用自报信息，应与服务端 channel 分开。

来源、账户、收款清单和备注均参与幂等请求摘要。应用支持配置的代次与安全版本保存在执行快照中，客户端原请求重放不重新绑定配置。交易提交后来源信息保持稳定。历史记录只在能从支付订单唯一追溯到应用时补录；不明确的历史信息保持为空，不虚构来源或操作者。

查询同时受账户所有权、交易参与者身份和应用授权约束。公开备注不意味着完整交易可被全站匿名检索。付款方授权人员能看到整笔付款和私有备注；收款人只看到自己的收款项和整笔公开备注。平台审计访问应留痕。

## 六、用户支付与第三方收银台

### 6.1 用户直接转账

用户登录 Rice 后选择付款账户、收款账户、金额和备注。多个收款项共用一笔交易，明细金额和备注独立。普通个人账户可直接确认，有支出策略的账户进入审批。

应用通过托管收银台引导用户付款时，可以收款到任意已获得该应用 collect 授权的账户。收款人无需单独创建“商户”身份。纯 Rice 用户之间直接转账无需应用和应用授权。

### 6.2 建单与确认

继续使用 `POST /v1/payment-intents` 和 `GET /v1/payment-intents/{id}`。以下内容属于拟扩展契约。

```json
{
  "external_order_id": "order-20261112-001",
  "payee_account_id": "<已授权账户 ID>",
  "amount": "10",
  "public_note": "购买纪念卡"
}
```

旧客户端省略 `payee_account_id` 时使用应用迁移保留的默认收款账户；没有默认收款账户时必须明确提交。资产从收款账户确定，不接受不匹配的 point_id。

建单快照保存应用、账户、积分、金额、备注、返回地址及相关授权版本。名称及默认收款配置变更只影响新建订单；授权安全换版按 4.4 终止旧请求，应用和授权的实时状态仍在执行时检查。改变账户、金额、备注或其他业务参数后复用外部订单号返回 409。

Rice 收银台展示应用、收款账户名称及所有者、积分、金额和公开备注。第一版登录付款人只可选择自己拥有、无多签支出策略的同资产付款账户，服务端检查账户控制权和实时策略。持有链接只授予定位订单的能力，不能直接扣款。

仍采用创建后 30 分钟有效期。确认时锁定订单，重新检查状态、授权和余额，原子提交扣款、收款和成功状态。余额不足时保持 pending，允许用户在有效期内重试。成功状态、订单 ID、到账交易 ID 和商户幂等交付规则保持兼容。

收银台不允许应用凭证替代用户确认。App、collect 授权或任一账户被停用后，未付款订单拒绝执行。用户另一个未停用账户不能被自动选中代扣。

### 6.3 收银台状态与多签范围

第一版托管收银台不接受多签付款账户，页面说明原因，服务端也必须拒绝，错误码为 `payer_requires_approval`。若账户在展示之后新增支出策略，确认时仍拒绝扣款，订单保持 pending，用户可明确选择另一个符合条件的账户。个人直接转账及应用 payout 仍支持多签；收银台多签留待后续增加订单级审批流程，不能复用普通转账提案后绕开订单完成处理。

payment-intent 状态为 pending、succeeded、expired、canceled。成功与终止状态不可逆；暂停应用或授权仅阻止执行，不直接取消订单，恢复后仍受原期限约束。授权撤销、授权到期或安全配置换版使绑定它的未完成订单 canceled，并记录终止原因。状态读取及执行均须计算有效状态，不能依赖后台批量更新及时运行。成功订单不受之后撤销影响。

pending 的失败确认不固定付款账户；只有成功交易记录实际付款账户。并发由不同用户或账户确认同一订单时，仅第一个合法提交可以扣款，其他请求返回已经完成，不得再扣第二个账户，也不得将其显示为当前用户付款成功。应用交付以服务端订单和交易为准，用户返回浏览器不代表成功。

## 七、应用主动付款

主动付款只允许使用已授予 payouts:write 的明确付款账户。收款授权、持有应用密钥或拥有应用本身，都不自动授予支出权限。付款不增发积分。

建议新增 `point_payouts`，保存应用、付款账户、完整收款清单、备注、外部订单号、授权版本、有效期、状态、执行错误和到账交易 ID。

```json
{
  "external_order_id": "salary-202611-001",
  "payer_account_id": "<已授权付款账户 ID>",
  "public_note": "工资",
  "private_note": "内部工资批次 A",
  "recipients": [
    {"account_id": "<A 账户 ID>", "amount": "100", "note": "一月份工资"},
    {"account_id": "<B 账户 ID>", "amount": "40", "note": "兼职补贴"}
  ]
}
```

收款账户必须与付款账户使用相同积分。辅助解析接口可将用户 handle 转成该积分的默认个人账户，但付款单一旦创建就固定实际账户 ID。一个账户不能同时作为本次付款的付款方和收款方；同一收款账户需要多条独立备注时保留明细行，余额按合计处理。

### 7.1 状态、幂等与查询

| 状态 | 含义 |
| --- | --- |
| pending | 已保存固定请求，可执行或按 last_error 修复条件后重试 |
| pending_approval | 等待付款账户的支出策略审批 |
| succeeded | 已入账，关联唯一交易 ID |
| expired | 超过付款单有效期，不能再执行 |
| canceled | 未执行前显式取消，或绑定授权/策略永久失效；保存终止原因 |

`POST /v1/payouts` 先幂等保存付款单，再尝试执行。首次有效建单返回 201，相同请求重放返回已有付款单和当前状态，不自动重复尝试失败的扣款。执行条件不满足时保留 pending 和明确 last_error，不产生部分分录。

`POST /v1/payouts/{id}/execute` 显式重试，重复执行成功付款单只返回原结果。`GET /v1/payouts/{id}` 只读查单。创建、查询和重试均按应用隔离。

以 `(app_id, external_order_id)` 唯一识别付款单，接口类型与收款订单各自隔离。完整付款账户、收款项、金额、备注及执行关联参与摘要。修改任一项返回冲突。到账交易使用付款单 ID 形成稳定幂等键。

### 7.2 限额与多签

授权必须明确单笔总额、每日总额和有效期；启用 payouts:write 时不得用空值隐式表示无限额度。每日口径采用 UTC，并在授权页面明确显示。批量付款按所有收款项之和计入额度。并发执行在同一事务中锁定额度用量行、扣款和记账；失败不消耗用量。退款不自动恢复已用的风控额度。

若账户已有多签支出策略，主动付款进入 pending_approval。提案绑定应用、授权版本、完整收款清单、金额、备注和期限。授权撤销、授权安全换版、策略换版或内容变化后不能执行原审批；对应未完成 payout 终止，重新发起须新订单号和新审批。执行时重新检查实时权限、限额及余额。

第一版待审批不冻结余额，也不预占每日额度。达到门槛后按实时条件执行，余额或额度不足可以在有效期内由有权执行者重试。单个付款单最多对应一笔记账交易。

### 7.3 多签统一执行与原子边界

payout 保存付款账户当前策略 ID 和 `spend_policy_version`（无策略时 ID 可空，但版本必填）。账户支出策略新增、替换、移除均在锁内递增该版本，永不回退；即使经历“无策略 → 多签 → 无策略”，原订单也因版本不同永久失效。有策略时，创建付款单和唯一关联提案必须在同一保存事务完成；应用仅凭 payouts:write 可请求审批，不被当作用户签署人。提案通过专用关联保存 app_id、grant_id、grant_version、payout_id、policy_id、spend_policy_version、请求摘要及期限。`payout_id` 在提案中唯一，payout 和提案最终必须引用同一 transaction_id。

只有当前有效策略中的不同有效签署人可签署，重复签署不增加票数；应用凭证不算一票。签署只保存审批记录，不直接扣款；达到门槛后仍保留 pending_approval，并返回 `approval_ready=true`。应用通过 execute 或当前有效签署人通过 Rice 执行按钮触发统一执行器。第一版不自动调度执行，不设置无人处理的中间 executing 状态。

既有 `execute_spend` 收到关联 payout 的提案必须路由到同一执行器，禁止走普通提案的直接记账分支。签署人入口和应用入口只在调用方鉴权上不同，两者必须检查应用、原授权及版本、实时策略及版本、签署门槛、期限、账户限制、余额和限额。策略新增、替换或移除均使原 payout 失效；不能通过移除多签策略让旧单改走直接付款。

统一执行器在一个数据库事务内完成：锁定并校验所有对象 → 原子校验/消耗额度 → Point 记账 → 更新提案和 payout 的同一交易引用及成功状态。Point 核心只执行已经通过该执行器验证的上下文，不能接受客户端传入“已审批”标志。普通无关联提案继续执行原账户支出策略。

余额或额度不足时保持原待处理状态并记录 last_error；所有资金变化和用量回滚。失败诊断在回滚后以“仍未完成”为条件保存，不能覆盖并发成功状态。审批本身不预占资金；成功、取消、过期或永久失效后不得再执行。

### 7.4 故障恢复、查询和取消

创建使用两个明确阶段：事务 A 幂等保存固定付款单及必要提案；提交后事务 B 尝试执行。若 A 提交后进程退出，单据仍可查到且无扣款；若 B 提交后响应丢失，查单必须返回 succeeded 和原交易。首次创建通常返回 201 及最新状态，但客户端必须将超时视为结果未知，不能换外部订单号盲目重付。

增加 `GET /v1/payouts?external_order_id=...` 和 `GET /v1/payment-intents?external_order_id=...`，查询当前凭证所属应用下的唯一订单，成功返回单个 data 对象，不存在返回 404，参数须按 URL 编码。两种订单命名空间独立。查询不创建或执行订单。

相同 POST 重放先校验凭证并查找已有订单，然后比较规范业务请求摘要；一致返回原订单当前有效状态，差异返回 409。已有订单读取不要求应用或 grant 当前可写；暂停或过期期间也只能只读返回。不存在时再做实时建单授权检查。省略默认收款账户的旧请求重放使用原订单解析快照比较，不能重新解析新默认账户；服务端生成的期限、当前授权版本、返回地址配置不得加入客户端重放比较而造成假冲突，另存执行快照及其摘要。

创建 payout 支持可选 expires_at（UTC 时间），默认创建后 24 小时，必须晚于当前时间且不超过 7 天；执行还受原授权到期限制。提案期限与 payout 一致。有效期后原单不可延长；先查清旧单终态，再用新订单号发起。有效状态判定顺序固定为：已成功/已持久化终态优先，其次原单期限到达判 expired，其次应用撤销、绑定授权、应用积分支持配置或策略永久失效判 canceled，最后才判断暂停等临时执行限制；查询和写入使用同一规则。

增加 `POST /v1/payouts/{id}/cancel`，有效应用凭证可取消自己的未完成单，即使应用已暂停或原 grant 已撤销；账户所有者也可在 Rice 页面取消。取消是减少权限的操作，不扣款，与执行持有相同对象锁；取消先提交则执行失败，执行先提交则取消返回 409 already_succeeded。重复取消返回原终止结果。撤销密钥无法取消，须通过账户所有者页面处理。过期或取消后的提案也不能执行。

### 7.5 每日限额的稳定计数

`point_app_usage` 使用 `(app_id, account_id, usage_date_utc)` 唯一键，而非 grant_id 或版本作为计数边界。修改、暂停、撤销再授权均不能重置当天用量；使用历史额度与当前有效版本的限额比较，限额调低到已用值以下时剩余额度按零计算。grant 之间不复制或删除用量。

执行在取得相关锁后读取数据库当前 UTC 时间，确定日期并检查到期；建立用量行使用唯一键冲突安全的 upsert，然后锁行。同一执行事务仅为成功付款增加一次整批总额；无额度和余额预占。时间口径是锁内执行时刻，不是建单、签署或响应时刻。

该限额是每个应用对每个账户的限额。两个应用的授权额度相互独立，不承诺账户整体每日支出上限；第一版不新增账户总限额。界面必须展示这一范围。若后续引入账户总限额，必须与各应用额度在同一事务检查，不能用当前授权限额冒充账户总限额。

## 八、停用与合规控制

| 控制对象 | 范围 |
| --- | --- |
| 应用暂停或过期 | 阻止该应用的新建请求、未完成订单确认和主动付款；保留历史查询 |
| 撤销某账户的应用授权 | 只阻止该应用操作该账户，其他有效授权继续使用 |
| 账户 debit_blocked | 所有渠道均不能从该账户支出或新增冻结 |
| 账户 disabled | 所有渠道拒绝新收款及支出 |
| 所有者禁用 | 按现有身份风控限制其管理和资金操作，不能新建钱包绕过身份级限制 |

风控原因、操作者、时间和版本写入审计记录。账户限制与应用限制应在 Point 执行入口统一生效，不能仅在前端隐藏按钮。所有资金入口应经过同一个授权和状态校验流程。

账户状态变更、应用暂停、授权撤销与执行使用兼容的锁协议。新流程统一按资产、应用、应用积分支持配置、账户授权、订单、关联提案、排序后的账户、额度用量锁定；不涉及某对象的流程跳过它。改造现有收银台锁顺序并测试并发停用和执行，避免新旧流程锁顺序相反。

多个商家钱包即使属于同一用户也能分别限制。若违规属于账户所有者而非某个钱包，应使用所有者级控制，不能只封其中一个账户。

## 九、拟定接口与页面

以下接口均是待实施方案。现有只按 point_id 定位钱包的接口继续兼容，内部使用默认账户映射。

| 入口 | 用途 |
| --- | --- |
| `GET /api/point-accounts?point_id=...` | 当前用户的账户列表及逐账户余额 |
| `POST /api/point-accounts` | 在指定积分下创建命名账户，接受创建幂等标识 |
| `PATCH /api/point-accounts/{id}` | 所有者修改名称等允许的展示字段 |
| `PUT /api/point-account-defaults/{point_id}` | 所有者切换默认个人账户 |
| `POST /api/point-accounts/{id}/close` | 检查条件后归档账户 |
| `GET /api/point-accounts/{id}/transactions` | 按权限查看该账户记录 |
| `POST /api/point-accounts/{id}/transfers` | 当前用户从指定账户发起转账 |
| `POST /api/payment-apps/{id}/account-grants` | 账户所有者确认给应用授权 |
| `PATCH /api/payment-apps/{id}/account-grants/{grant_id}` | 修改限额或有效期产生安全新版本；暂停仅改变状态和审计修订 |
| `DELETE /api/payment-apps/{id}/account-grants/{grant_id}` | 撤销授权，保留审计记录 |
| `POST /v1/payment-intents` | 收款应用为授权账户建收银台订单 |
| `GET /v1/payment-intents/{id}` | 应用查收款订单 |
| `GET /v1/payment-intents?external_order_id=...` | 按外部订单号恢复收款结果 |
| `POST /v1/payouts` | 具有账户付款授权的应用建主动付款单 |
| `POST /v1/payouts/{id}/execute` | 按有效授权执行或重试付款 |
| `GET /v1/payouts/{id}` | 应用查主动付款单 |
| `GET /v1/payouts?external_order_id=...` | 按外部订单号恢复付款结果 |
| `POST /v1/payouts/{id}/cancel` | 取消未完成付款，和执行并发互斥 |

创建账户时不开放修改 owner_type、owner_id、余额或发行权限。用户和节点的授权入口分别沿用现有身份检查。

前端“我的积分”增加账户选择、新建商家钱包和账户管理。每个账户提供送积分、接收码和积分记录。接收链接明确绑定资产及账户，不包含扣款凭证。转账确认页必须展示付款账户与收款账户，商家主动付款授权另有确认页面。

开发者页面分别管理应用和账户授权，展示来源账户、允许动作、限额、有效期及状态。平台管理端提供应用暂停与账户限制入口。交易详情展示可见的应用、渠道、业务引用和账户信息。

## 十、发行、冻结、备注与账本不变量

多账户不改变发行规则。每种资产保留一个专用发行账户，初始分配和后续 mint 的收款明细直接指定 account_id。普通应用及 payouts:write 无权增发。

稻米沿用现有管理员短信验证向节点发放的规则；其他资产按各自已配置的发行策略执行。多签审批、累计发行上限、销毁和供应量对账保持现有语义。

一笔交易只涉及一种资产，分录合计为零。固定顺序锁账户、检查余额、写入交易、收款明细、分录及余额更新都在同一数据库事务内完成。任一项失败整笔回滚。金额采用规范正整数字符串，账本使用 bigint，累计统计使用不会溢出的聚合口径。

冻结固定在原账户，不随默认账户切换迁移。任务和活动的后续划扣、部分结算及解冻均使用原冻结引用。退款引用原交易并返回原付款账户。冻结账户或已归档账户的退款需经过已定义的受控流程。第三方退款接口仍单独设计，不能用普通 payouts 冒充原交易退款。

公开备注、私有备注和逐收款项备注继续独立保存。应用查单默认只返回交付需要的字段，私有备注的访问需付款账户的明确权限。

## 十一、兼容迁移与发布

迁移以增量元数据和索引改造完成，不重新导入余额，不复制现有账户，不改变现有账户 ID，也不重放已完成资金交易。

1. 备份并审计当前账户、余额、冻结、默认解析调用点、应用、订单及多签策略。
2. 新增账户名称、用途、默认映射、应用授权与付款单结构。为已有个人和节点账户回填名称及默认映射，系统账户保持现状。
3. 将全部所有者查账户的业务逻辑改为默认映射；审计直接 Repo.get_by 的调用，防止多账户后产生歧义。
4. 为已有应用建立默认账户及 collect、read_orders 授权，保留原应用 ID、密钥、收款账户、历史订单快照和已签发接收链接的兼容解析。
5. 写入新旧并发约束并验证，再撤销用户账户原唯一索引，开放多账户创建。并发建默认账户与建商家钱包必须有测试覆盖。
6. 先发布支持默认映射且尚未开放多账户创建的后端，再发布前端，最后开启多账户功能。旧版本程序不能与已开放多账户的数据混跑。
7. 验证原个人稻米余额和累计、DEMO 余额、节点余额、冻结、业务后续结算、收银台及应用密钥均保持正确。
8. 在独立测试账户上验证商家钱包、应用授权和付款，记录测试交易或使用明确的回滚夹具，完成逐账户和供应量对账。

回退边界分两段。尚未产生额外账户时，可撤销新增元数据并回到兼容版本。产生同资产多账户后，回退不能恢复旧唯一索引或简单换回旧程序；应关闭新增功能并运行支持多账户数据的兼容版本。若业务决定合并账户，需逐账户结清授权、冻结、未完成请求并通过可审计转账处理资金，另行审批迁移。

旧稻米到 Point 的切换已经在测试站完成，本次不再次执行 LegacySnapshot 导入。生产站是否采用旧稻米切换流程需单独核对实际状态。

## 十二、实施阶段与验收

| 阶段 | 交付 | 验收重点 |
| --- | --- | --- |
| A 多账户与兼容解析 | Account 名称及用途、默认映射、账户管理和账户 ID 收款码 | 同资产多账户隔离、并发默认创建、既有接口和历史业务引用不变 |
| B 应用归属与授权 | 应用多账户绑定、收付款分权、交易来源、暂停和到期 | 凭证不能伪造来源，不能越权操作其他账户，旧应用兼容 |
| C 用户收银台账户选择 | 指定收款账户、无多签付款钱包选择、点对点托管支付 | 快照稳定、自转与内部划转区分、停用后确认被拒绝 |
| D 商家主动付款 | payouts、限额、批量备注、查询、重试及多签衔接 | 余额和额度并发安全、幂等、批量失败回滚、审批不能绕过 |
| E 文档与测试发布 | 前后端、Demo、集成指南及 OpenAPI 同步 | 在 xjdao.net 验证真实入口，确认后再安排生产发布 |

必须覆盖以下回归项。

- 同用户、同积分的多个账户可独立收款和支出，任何账户余额不足都不能从其他账户补扣。
- 旧 handle 和 DID 收款进入默认个人账户，商家接收码始终进入明确账户。
- 切换默认账户不改变旧订单、应用授权、多签提案和业务冻结的账户。
- 共享所有者不等于共享应用授权；新钱包和新权限默认不授权。
- 两个应用操作同一账户时仍按应用隔离订单和幂等空间。
- 省略或伪造应用、账户及渠道参数不能绕过限制。
- 暂停、授权撤销、到期与付款并发时，按锁内有效状态决定是否执行。
- 主动付款成功、额度消耗、余额和分录同时提交；失败全部回滚。
- 相同请求重试不重复记账，账户、金额、收款清单、备注或来源变化返回冲突。
- 备注和流水权限按实际账户参与关系过滤，同一用户名下其他账户也不能把授权自动扩散给应用。
- 同所有者内部划转不增加用户级累计收入，账户累计与总供应量可对账。
- 旧应用凭证、旧接口、稻米历史累计、节点业务和测试 Demo 在迁移后继续通过验收。

新增评审验收项：

- 从旧 execute_spend 入口执行关联 payout 仍检查 app/grant、限额并同步单据状态；撤销后即使已达签署门槛也不能扣款。
- 收银台不能选择多签账户；页面打开后新增策略也不能绕过服务端校验。
- 撤销再授权不能复活旧请求，安全换版终止旧请求，暂停恢复仅在原期限内继续。
- 模拟保存后崩溃及提交后响应丢失，按 external_order_id 恢复且不重复扣款；暂停期间重放无写入。
- 修改授权版本及当天撤销再授权均不重置额度；并发首次用量写入、UTC 跨日和取消/执行竞争均有覆盖。

确认本方案后再修改业务代码、数据库结构和发布配置。

## 十三、流程图与表关系

以下 Mermaid 图属于待实施设计，可在支持 Mermaid 的 Markdown 阅读器和 GitHub 中查看。图中省略部分普通字段；约束与异常处理以正文为准。

### 13.1 用户托管支付流程

```mermaid
sequenceDiagram
    actor U as 付款用户
    participant D as 第三方应用服务端
    participant R as Rice API 与收银台
    participant DB as 数据库与 Point 账本
    D->>R: 创建 payment-intent（应用凭证、外部订单号）
    R->>DB: 验证 collect 授权并幂等保存收款快照
    DB-->>R: pending 订单
    R-->>D: 订单 ID 与 checkout_url
    D-->>U: 跳转 Rice 收银台
    U->>R: 登录，选择无多签账户，核对并确认
    R->>DB: 事务内锁定对象，检查状态、授权、策略和余额
    alt 可执行
        R->>DB: 原子写入交易、分录、余额及订单 succeeded
        R-->>U: 支付完成，允许返回应用
    else 余额不足或临时限制
        R-->>U: 保持 pending，说明原因，不扣款
    else 到期或授权永久失效
        R-->>U: expired 或 canceled，不能继续
    end
    D->>R: 按订单 ID 或 external_order_id 查单
    R-->>D: 权威状态及成功时的交易 ID
    alt succeeded 且订单、金额、资产与预期匹配
        D->>D: 持久化成功结果并幂等交付
    else pending
        D->>D: 保持待支付，退避查单
    else expired 或 canceled
        D->>D: 终止本次订单，不交付
    else 字段不匹配
        D->>D: 停止交付，记录异常供核查
    end
```

建单响应丢失时，应用先按 external_order_id 查单；尚未找到可用完全相同请求和订单号重放创建，不能生成新号盲目重试。应用查单和交付不依赖用户点击返回。第一版采用服务端查单，不新增 webhook。收银台链接只能定位订单，不能代替用户登录和确认。

### 13.2 payment-intent 状态机

```mermaid
stateDiagram-v2
    [*] --> pending: 合法幂等建单
    pending --> pending: 余额不足、暂停或多签账户被拒绝
    pending --> succeeded: 用户确认且原子提交成功
    pending --> expired: 达到订单期限
    pending --> canceled: 原授权或积分支持失效，应用撤销
    succeeded --> [*]
    expired --> [*]
    canceled --> [*]
```

有效状态判定顺序为已成功或已持久化终态、订单自身过期、永久失效、临时限制；与 7.4 共用规则。所有状态支持授权范围内只读查询；终态重放不重新扣款。暂停本身不是订单状态，恢复后仍检查原期限。第一版没有第三方 payment-intent 主动取消接口，canceled 由永久失效规则产生。

### 13.3 payout 创建、审批、执行和恢复

```mermaid
flowchart TD
    A[应用提交外部订单号和固定付款清单] --> Auth[验证凭证并确定真实 app_id]
    Auth --> B{该 app_id 下已有相同订单号？}
    B -->|是| C{规范业务请求相同？}
    C -->|否| X[409 幂等冲突]
    C -->|是| Q[只读返回原单及有效状态]
    B -->|否| D[验证当前应用、授权、账户及请求]
    D --> E[事务 A：保存 payout 和必要的唯一多签提案]
    E --> F{有多签策略？}
    F -->|有| G[pending_approval：等待签署]
    F -->|无| H[事务 B：统一执行器尝试执行]
    G --> I[签署达到门槛，仅标记可执行]
    I --> J[应用 execute 或有效签署人手动执行]
    J --> H
    H --> K{锁内检查结果}
    K -->|允许| L[额度、账本、提案及 payout 成功原子提交]
    K -->|余额或额度不足、暂停| M[回滚资金变化，保留原待处理状态]
    K -->|期限或绑定权限永久失效| N[expired 或 canceled]
    M --> J
    E -.->|保存后中断| O[按 external_order_id 查单恢复]
    L -.->|响应丢失| O
    O --> Q
    Q --> Result{恢复结果}
    Result -->|pending| J
    Result -->|pending_approval| G
    Result -->|succeeded| Done[返回原交易并对账，禁止再次付款]
    Result -->|expired 或 canceled| Stop[终止，不执行]
    Cancel[应用或账户所有者取消] --> CancelLock[按执行相同顺序锁定对象]
    CancelLock --> Can{锁内有效状态}
    Can -->|待处理| Cancelled[持久化 canceled]
    Can -->|已取消或过期| N
    Can -->|已成功| Conflict[409 already_succeeded]
```

恢复得到 pending 时，调用方可显式 execute；恢复得到 pending_approval 时，先检查 approval_ready；成功只做幂等交付或对账，不能另建单补付。无效请求在事务 A 之前拒绝，不创建无意义付款单。

### 13.4 payout 状态机

```mermaid
stateDiagram-v2
    [*] --> pending: 无多签策略建单
    [*] --> pending_approval: 有多签策略且同时建立提案
    pending --> pending: 可恢复执行失败
    pending_approval --> pending_approval: 签署、达到门槛或可恢复执行失败
    pending --> succeeded: execute 原子提交
    pending_approval --> succeeded: 门槛满足且统一 execute 原子提交
    pending --> canceled: 显式取消、授权或积分支持失效、策略版本变化
    pending_approval --> canceled: 显式取消、授权或积分支持失效、策略版本变化
    pending --> expired: 到达期限
    pending_approval --> expired: 到达期限
    succeeded --> [*]
    canceled --> [*]
    expired --> [*]
```

pending 的“无策略”快照若变化，同样 canceled；pending_approval 不降级为 pending。应用暂停、额度不足不清除已有有效签署。终态不恢复，成功单只返回原 transaction_id。

### 13.5 多签与统一执行的事务边界

```mermaid
flowchart TD
    P[固定 payout 内容和策略快照] --> S[不同有效签署人分别批准]
    S --> T{达到当前策略门槛？}
    T -->|否| W[继续等待]
    W --> S
    T -->|是| Ready[approval_ready：尚未扣款]
    Ready --> App[应用调用 payout execute]
    Ready --> User[签署人调用原 execute_spend]
    User --> Route[识别 payout 关联，路由统一执行器]
    App --> Auth[鉴别调用方身份]
    Route --> Auth
    subgraph Atomic[单一数据库事务]
        Lock[按统一顺序锁定资产、应用、积分支持、授权、订单、提案、账户和用量]
        State{锁内有效状态}
        Check[校验应用、积分支持、原授权及版本、策略版本、门槛、账户、余额和额度]
        Book[扣减额度并写入 Point 交易、明细、分录及余额]
        Finish[提案与 payout 写入同一交易 ID 和成功状态]
        Lock --> State
        State -->|待处理且未到期| Check
        State -->|已成功| Replay[只读返回原交易]
        State -->|取消或过期| Closed[拒绝执行，不记账]
        Check --> Book --> Finish
    end
    Auth --> Lock
    Finish --> Commit[提交后返回 succeeded]
    Check -->|不满足| Rollback[整笔资金操作回滚]
    Book -->|任一写入失败| Rollback
    Finish -->|状态或关联更新失败| Rollback
    Commit -->|提交失败或响应丢失| Unknown[结果未知，按原订单号查单确认]
```

图中“扣减额度”指增加当日已用金额，和账本同时提交。签署记录独立于资金执行事务保存。原 execute_spend 不能直接绕到 Book；所有失败均不得留下部分分录或额度消耗。

### 13.6 授权代次与用量边界

```mermaid
flowchart LR
    G1[grant A / version 1] -->|暂停| GS[同一 grant / 同一 version]
    GS -->|恢复且未到期| G1
    G1 -->|修改权限、限额或期限| G2[grant A / version 2]
    G1 -->|撤销或到期| End[grant A 永久终止]
    End -->|所有者重新授权| G3[新的 grant B]
    G1 -.-> O1[绑定 A v1 的待处理请求]
    G2 -.->|使旧请求 canceled| O1
    End -.->|使旧请求 canceled| O1
    G3 -.->|不能复活| O1
    G1 --> Usage[同一 app_id + account_id + UTC 日期用量]
    G2 --> Usage
    G3 --> Usage
```

暂停恢复只改变实时执行条件；安全版本变化使旧请求终止。每日用量不随授权代次或版本变化重置。此图展示一次代次变化示例，version 2 和新 grant B 同样支持暂停、恢复、换版和终止。

### 13.7 账户与账本表关系

```mermaid
erDiagram
    users ||--o{ point_accounts : owns_user_accounts
    points ||--o{ point_accounts : denominates
    point_accounts ||--|| point_balances : has_balance
    point_accounts ||--o| point_account_defaults : selected_as_default
    points ||--o{ point_transactions : records
    point_transactions ||--o{ point_entries : books
    point_accounts ||--o{ point_entries : debited_or_credited
    point_transactions ||--o{ point_recipients : details
    point_accounts ||--o{ point_recipients : receives
    point_accounts ||--o{ point_holds : reserves
    point_accounts ||--o{ point_spend_policies : versions
    point_spend_policies ||--|{ point_spend_signers : defines_signers
    point_spend_policies ||--o{ point_spend_proposals : governs
    users ||--o{ point_spend_signers : represents
    point_accounts ||--o{ point_spend_proposals : spends_from
    point_spend_proposals ||--o{ point_spend_approvals : collects
    point_spend_signers ||--o{ point_spend_approvals : signs
    point_transactions |o--o| point_spend_proposals : completes
```

所有者是 user/node/system 的多态引用；图中仅展开 user，不能理解为所有 Account 都有 users 外键。账户创建后须具备唯一余额记录，兼容迁移需补齐现有零余额账户的缺失行。默认映射由 `(point_id, owner_type, owner_id)` 唯一定位，并用复合外键保证所有者和积分一致。部分管理类交易可以没有资金分录；资金交易必须具备完整且合计为零的分录。策略历史保留，每个账户最多一个当前策略。

### 13.8 应用、订单、多签与额度表关系

```mermaid
erDiagram
    users ||--o{ point_payment_apps : develops
    point_payment_apps ||--o{ point_app_account_grants : authorized_for
    point_accounts ||--o{ point_app_account_grants : authorizes
    point_app_account_grants ||--|{ point_app_account_grant_versions : retains_config
    point_app_account_grant_versions ||--o{ point_payment_intents : snapshots_version
    point_app_account_grant_versions ||--o{ point_payouts : snapshots_version
    point_payment_apps ||--o{ point_payment_app_points : supports
    points ||--o{ point_payment_app_points : asset
    point_payment_app_points ||--o{ point_payment_intents : binds_support_epoch
    point_payment_app_points ||--o{ point_payouts : binds_support_epoch
    point_payment_apps ||--o{ point_app_usage : measures
    point_accounts ||--o{ point_app_usage : scopes_daily_usage
    point_payment_apps ||--o{ point_payment_intents : creates_collection
    point_app_account_grants ||--o{ point_payment_intents : binds_grant_snapshot
    point_accounts ||--o{ point_payment_intents : receives_payment
    point_transactions |o--o| point_payment_intents : completes
    point_payment_apps ||--o{ point_payouts : creates_payout
    point_app_account_grants ||--o{ point_payouts : binds_grant_snapshot
    point_accounts ||--o{ point_payouts : pays_from
    point_spend_proposals |o--o| point_payouts : optional_unique_approval
    point_spend_policies |o--o{ point_payouts : snapshots_policy
    point_transactions |o--o| point_payouts : completes
    point_payment_apps |o--o{ point_transactions : attributed_source
```

关键落库约束如下。订单用 `(grant_id, grant_version)` 复合外键引用不可变授权版本。应用积分支持表在第十四节定义。

| 表 | 关键字段与约束 |
| --- | --- |
| point_app_account_grants | id、app_id、account_id、version、status、scopes、限额、expires_at；每对应用/账户最多一个未撤销授权；历史安全版本写入 point_app_account_grant_versions，唯一 (grant_id, version)，配置内容不可修改；状态变更另写审计事件 |
| point_app_usage | app_id、account_id、usage_date_utc、used_amount；前三项唯一；used_amount 非负，跨授权版本持续累计 |
| point_payment_intents | app_id、external_order_id、payee_account_id、point_id、grant_id、grant_version、应用积分支持代次、业务请求摘要、执行快照、expires_at、status、终止原因、transaction_id；应用内外部订单号唯一 |
| point_payouts | app_id、external_order_id、payer_account_id、point_id、grant_id、grant_version、policy_id 和 spend_policy_version 快照、应用积分支持代次、固定 recipients、两级备注、业务请求摘要、执行快照、期限、状态、last_error、transaction_id；应用内外部订单号唯一 |
| point_spend_proposals | 增加可空且唯一的 payout_id 及应用授权快照；一单最多一份提案；签署与最终执行使用相同内容摘要 |
| point_transactions | source_app_id 可空；新应用支付来源由服务端派生；订单成功时 transaction_id 非空且单据内唯一关联 |

payout 的待执行收款清单作为不可变结构保存；成功后才生成账本 point_recipients，不能将待审批明细当作已入账记录。订单、账户、交易之间沿用 point_id 复合外键约束；授权必须与该订单的应用和收/付款账户对应。多签提案和 payout 的同一交易引用由统一事务及可延迟一致性约束保证，两个普通外键本身不足以保证相等。

### 13.9 取消、撤销与执行的并发顺序

```mermaid
sequenceDiagram
    participant A as 执行请求
    participant B as 取消或授权撤销请求
    participant DB as 数据库
    alt 执行先取得兼容锁并提交
        A->>DB: 按统一顺序加锁、校验并原子付款
        B->>DB: 请求相同锁，等待
        DB-->>A: succeeded 与交易 ID
        DB-->>B: 获得锁并读取最新状态
        B->>DB: 取消返回 already_succeeded；撤销只影响后续执行
    else 取消或撤销先取得锁并提交
        B->>DB: 取消订单或永久撤销原授权
        A->>DB: 等待后获得锁，重新读取状态
        DB-->>A: canceled 或原授权已失效
        A-->>A: 不扣款、不消耗额度
    end
```

授权撤销不必在同一事务批量锁定全部订单：执行必锁原授权行，读取时按原授权终止状态判 canceled。后台状态落库只用于整理，不是阻止扣款的前提。暂停也使用同一锁协议，但不会永久终止待处理订单。临时锁等待或死锁重试必须保留原幂等键。

### 13.10 用户直接转账及同用户账户划转

```mermaid
flowchart TD
    Start[用户登录，选择付款账户和同积分收款清单] --> Resolve[handle 解析为默认账户，或使用明确 account_id]
    Resolve --> Confirm[展示账户、所有者、各金额和备注，用户确认]
    Confirm --> Auth[验证会话、账户控制权和规范请求幂等键]
    Auth --> Existing{已有相同请求？}
    Existing -->|是| Replay[返回原结果；内容不同返回冲突]
    Existing -->|否| Policy{当前支出策略}
    Policy -->|无多签| Execute[锁内复查策略、状态和余额，原子记账]
    Policy -->|多签| Proposal[保存不可变普通转账提案]
    Proposal --> Sign[有效签署人审批达到门槛]
    Sign --> ExecProposal[原 execute_spend 校验当前策略和签署后原子执行]
    Execute --> Done[交易及各账户记录]
    ExecProposal --> Done
    Done --> Stats[同所有者划转排除用户级累计收入]
```

普通提案不关联 payout、不需要应用授权；关联 payout 的提案必须进入图 13.5 的统一执行器。任何执行失败都不留下部分分录。一个账户不能向自身付款；不同账户即使同属一人也必须检查付款余额，不能自动补扣其他账户。

### 13.11 账户所有者授权第三方应用

```mermaid
sequenceDiagram
    actor D as 应用开发者
    actor O as 账户所有者
    participant R as Rice 授权页面与 API
    participant DB as 数据库
    D->>R: 注册应用并声明支持的积分和模式
    R-->>D: app_id；登录所有者可查看应用密钥
    D-->>O: 提供应用授权入口，仅包含公开应用标识
    O->>R: 登录，查看真实应用身份及请求权限
    R-->>O: 显示自己的匹配积分账户、权限、限额、有效期
    O->>R: 明确选择账户并确认授权
    R->>DB: 检查账户管理权限、节点治理要求、应用积分配置
    R->>DB: 锁内创建 grant 及不可变 version 快照
    DB-->>R: 授权结果
    R-->>O: 授权成功，可随时管理或撤销
    D->>R: 用应用凭证查询本应用可用账户与积分能力
    R-->>D: 返回已授权账户和有效能力，不返回账户秘密
```

应用提供的链接参数只能预填申请内容；确认页以服务器可信数据为准。授权必须通过用户会话和防 CSRF 保护的确认请求，应用密钥不能替代账户所有者确认。节点账户按现有治理权限完成授权；支出多签策略仍逐笔生效。第一版不引入 OAuth token 交换，应用继续使用自身密钥及服务端 grant 关系。

## 十四、多种积分的创建与应用支持标准

本节所有新增接口、字段和流程均为待开发规范。当前通用积分已有内部 bootstrap 和发行审批逻辑，但尚不能把本节 API 当作已上线能力。

### 14.1 资产身份与金额标准

一个 Point 代表一个社区发行的独立资产。相同用户、账户名称或应用不会把两个 Point 合并；禁止不同积分相互扣抵、隐式兑换或混在一笔交易中。

| 字段 | 标准 |
| --- | --- |
| point_id | 服务端生成且永不复用的资产 ID，所有支付和授权以它为准 |
| issuer_community_id | 稳定社区标识；由已认证治理上下文确定，不接受任意客户端冒充 |
| code | 新资产使用 2–32 位大写 ASCII 字母、数字或下划线，首位为字母；同社区内规范化后唯一，创建后不可修改 |
| name | 1–80 字符展示名称，可修改；不能作为支付标识 |
| description | 可选、最长 2000 字符，纯文本展示 |
| decimals | 第一版固定为 0，仅整数积分；创建后不可修改 |
| status | draft、active、suspended、archived；状态变更写审计 |
| supply_cap | 可选累计铸造上限；null 必须由治理明确确认表示不限额，不能因字段遗漏自动放开 |
| issuance_mode | 服务端确定的 policy 或 legacy_rice；普通创建接口只能使用 policy |

不同社区可以有同名 code，界面必须同时展示发行社区和 point_id。既有资产 code 保持原值，迁移先审计规范化冲突，不重命名已发行资产；新建校验也应防止与旧名称规范化后冲突。RICE 的既有映射是受保护的社区配置，不能靠创建同名 code 获取稻米特权。

所有 API 金额用规范十进制整数字符串传输，不用 JSON 浮点数。付款金额必须为正；单项、批量合计、余额及发行计数均在数据库可表达范围内校验。统一上限为 9223372036854775807，累加过程先用不会溢出的类型计算再检查。零金额只用于展示余额，不允许零金额转账。

供应量区分累计铸造 `minted_total`、累计销毁 `burned_total` 与流通量 `circulating = minted_total - burned_total`。发行上限约束累计铸造；销毁不恢复铸造额度。冻结只在 available 与 held 间转移，不改变流通量。普通账户可用和冻结合计应与流通量一致；迁移期初发行计入历史铸造一次。

### 14.2 创建资格和发行权限

创建积分是社区治理能力，与注册支付应用、创建钱包分开。第一版仅允许平台已确认的社区管理员通过登录会话申请创建；服务端校验其该社区的 `points:create` 能力。成员默认没有此权限，应用密钥没有此权限。既有系统没有统一社区角色服务时，先由平台维护明确管理员映射，不允许首次请求者自动成为管理员。

创建请求指定资产元数据、发行上限和初始发行策略。通用 policy 模式沿用现有规则：至少两名不同的有效签署人，门槛不少于 2 且不超过签署人数。创建者不必是签署人；创建资产不等于批准发行。稻米继续采用现有管理员短信验证向节点发放的 legacy_rice 路径，该模式只能由平台维护的迁移/配置流程启用，第三方不能选择。

创建事务原子写入 draft Point、专用系统发行账户、零余额、发行配置和首版策略/签署人。任何失败全部回滚。请求按 `(issuer_community_id, client_request_id)` 幂等，相同内容返回原资产，变更内容返回 409。重复 code 使用明确冲突错误，不返回另一个无关资产作为幂等结果。

第一版 draft 通过一笔非空的 initial_allocation 提案完成首次发行和激活：创建提案时固定收款账户、金额、备注、策略及期限；批准达到门槛后执行，在同一事务内记账、更新发行计数并将资产变为 active。draft 可建立零余额账户供初始分配使用，但不能普通转账、应用收款或 payout。无需初始分配的零供应激活暂不支持。

后续 mint 同样经过当前发行策略和累计上限检查。修改发行策略或上限必须由原有效策略审批，不能用改资产展示信息的接口完成；降低上限不能低于已经累计铸造数。暂停资产时停止普通支付、新增冻结和发行，恢复后继续原订单期限；既有冻结的释放、受控结算和退款按第十节处理，不能由应用绕过暂停。

资产归档是永久操作：要求普通账户余额与冻结均为零、没有未完成业务、订单或发行/支出提案，且没有有效应用授权；保留历史 ID、账本和查询。需先清理业务并审计，不能通过归档清零余额。资产暂停/归档仅平台或获授权社区治理管理入口可执行，普通应用只能管理自身支持配置。

### 14.3 创建和发行的拟定接口

以下为治理侧登录接口，均需服务端权限检查和审计。可复用现有内部发行逻辑，路径不表示已经实现。

| 接口 | 行为 |
| --- | --- |
| `GET /api/points` | 分页列出可见资产元数据，支持社区过滤；不泄露余额或私有治理信息 |
| `GET /api/points/{id}` | 资产身份、状态、金额精度、发行社区及公开供应量 |
| `POST /api/communities/{community_id}/points` | 社区管理员幂等创建 draft 和首版发行策略 |
| `PATCH /api/points/{id}` | 有权管理员更新 name/description，不得修改身份、精度或供应量 |
| `POST /api/points/{id}/issuances` | 有权发起人提交 initial_allocation 或 mint 提案，固定收款清单 |
| `POST /api/points/{id}/issuances/{proposal_id}/approvals` | 当前有效签署人批准，重复签署不增加票数 |
| `POST /api/points/{id}/issuances/{proposal_id}/execute` | 有权执行者触发门槛、版本、期限及供应量检查，原子发行 |
| `POST /api/points/{id}/status-actions` | 有权治理操作者请求 suspend/resume/archive，不能绕过归档前置条件 |

创建请求最小示例：

```json
{
  "client_request_id": "community-service-point-001",
  "code": "SERVICE",
  "name": "社区服务积分",
  "decimals": 0,
  "supply_cap": "1000000",
  "issuance_policy": {
    "threshold": 2,
    "signer_user_ids": ["<user A>", "<user B>"]
  }
}
```

发行 API 接受规范金额字符串和明确 account_id；若需给尚无账户的用户分配，治理页面先通过账户解析/建户流程得到该资产默认账户，再固定到提案中。应用注册和用户建钱包都不会自动发放初始积分。

### 14.4 应用声明支持的积分

应用注册不自动支持全平台积分。新增 `point_payment_app_points` 显式声明应用接受的 point_id 及模式 collect/payouts，并为每种积分指定可选 `default_payee_account_id`。此表只表达应用产品配置，不授予资金权限。

| 字段/约束 | 含义 |
| --- | --- |
| id、app_id、point_id | 一次支持配置的稳定代次；同一 app/Point 最多一个未移除配置 |
| modes | collect、payouts 的非空子集；开启 payouts 仍必须取得 payouts:write grant |
| status | enabled、suspended、removed；removed 永久终止，重新添加使用新 ID |
| security_version | 修改 modes 时递增并终止旧版本未执行订单；暂停/恢复不递增 |
| default_payee_account_id | 可空；复合约束保证同资产，设置时检查该应用对它有 collect 授权 |
| 审计字段 | 配置人、时间、变更原因；订单保存 support_id 和 security_version 快照 |

新应用可以空配置注册，随后选择资产、启用模式并申请账户授权；配置完成前没有可支付积分。旧单钱包应用迁移为原 point_id 的 collect 配置及原默认收款账户，保留旧客户端行为。更改默认收款账户只影响新订单，不使旧快照失效。

应用开发者可以添加可见且 active 的资产；移除支持配置会终止该配置下未完成订单，且不能靠重新添加恢复。暂停只阻止新建和执行，恢复仍受原期限约束。资产本身 suspended 不等于应用移除配置：资产恢复后有效请求可继续。配置 removed 或 modes 换版按锁内快照永久失效规则处理；成功订单保持可查。

多资产应用应明确传 payee_account_id；也可传 point_id 选择该积分下的默认收款账户。两者都传必须匹配。为了兼容，两个字段都省略仅允许使用迁移保留的 `legacy_default_payee_account_id`；新应用必须指定资产或账户，不根据“当前只有一种可用积分”猜测。该兼容默认固定在原资产，不因启用第二种积分而切换。

### 14.5 有效支付能力计算与发现

某应用可以操作某账户，当且仅当以下条件同时成立：凭证有效、App 当前可写、Point active、应用支持配置 enabled 且包含请求模式、原账户 grant 具备相应权限且有效、账户允许当前方向、请求满足期限和其他限制。

collect 要求收款账户可收款；payouts 要求付款账户可支出，且满足限额与账户多签策略。余额不足属于执行结果，不让某种积分从应用支持列表里消失。应用声明了积分但没有钱包授权，属于“已配置但未就绪”，不能创建支付订单。

增加以下拟定接口：

| 接口 | 身份与行为 |
| --- | --- |
| `GET /api/payment-apps/{id}/points` | 应用开发者登录查看配置和就绪原因 |
| `POST /api/payment-apps/{id}/points` | 开发者添加明确 point_id 和 modes，不创建资金授权 |
| `PATCH /api/payment-apps/{id}/points/{support_id}` | 开发者更新 modes、默认收款账户或暂停/恢复；按上述安全版本规则处理 |
| `DELETE /api/payment-apps/{id}/points/{support_id}` | 开发者移除支持，保留历史配置和审计 |
| `GET /v1/capabilities` | 应用凭证读取本应用资产、授权账户、可用动作和受限原因 |

capabilities 返回 `point_id/code/name/issuer_community_id/decimals`、support_id/version、该应用已获授权的 account_id、grant_id/version、collect/payouts 的 enabled 与 reason。默认不返回余额、无关账户、其他应用授权或私有备注。原因码至少包含 point_inactive、app_suspended、support_disabled、grant_missing、grant_expired、account_blocked；查能力结果仅作发现和页面提示，不能作为后续支付授权凭证。

```json
{
  "data": [{
    "point_id": "<point ID>",
    "code": "SERVICE",
    "name": "社区服务积分",
    "issuer_community_id": "<community ID>",
    "decimals": 0,
    "accounts": [{
      "account_id": "<authorized account ID>",
      "collect": {"enabled": true},
      "payouts": {"enabled": false, "reason": "grant_missing"}
    }]
  }]
}
```

示例省略支持和授权版本等审计字段。每个 Point 独立定价，不提供兑换率、自动换币或跨资产支付；用户没有对应积分时返回余额不足或钱包不存在，不从另一种积分扣除。

### 14.6 执行集成与迁移要求

统一锁顺序扩展为：资产 → 应用 → 应用积分支持配置 → 原账户授权 → 订单 → 关联提案 → 排序账户 → 日用量。配置修改/移除使用兼容锁协议；执行必须检查 support_id/version，不能查找新代次替代旧配置。策略变更还需锁账户并递增 spend_policy_version，与支付的资产和账户锁保持一致。

建单事务保存应用支持配置和授权的原始快照，执行事务重查实时状态及安全版本。模式变更导致旧请求终止是第一版的保守规则；开启一种新模式也要求未完成请求重新建单，页面须提示影响。不同资产的请求、余额、默认钱包和额度不得混用。

旧资产元数据回填不改变 point_id、余额或发行规则；新资产规范只约束新建和明确的展示字段更新。旧应用回填支持配置、grant 及订单快照必须与前述兼容发布一起完成。旧订单无法唯一追溯快照时应先核对并隔离处理，不能猜测为其他资产。

新增实施内容：阶段 A 增加支出策略版本；阶段 B 增加应用积分支持与 capabilities；在 B 前完成治理侧多积分创建、元数据规范及发行生命周期设计的落地；阶段 E 更新 Demo 的资产选择、集成指南与 OpenAPI。测试至少覆盖社区越权创建、规范化 code 冲突、重复创建、初始发行重复执行、跨资产拒绝、应用声明但无 grant、支持移除再添加不复活旧单，以及多资产应用旧默认收款兼容。

### 14.7 多积分创建与首次发行流程

```mermaid
flowchart TD
    Admin[社区管理员登录] --> Permission[校验社区 points:create 权限]
    Permission --> Request[提交资产规范、上限、发行策略和幂等标识]
    Request --> Draft[原子创建 draft、发行账户、零余额及初版策略]
    Draft --> Allocate[提交非空 initial_allocation 提案]
    Allocate --> Approve[当前有效发行签署人独立批准]
    Approve --> Quorum{满足门槛且版本、期限有效？}
    Quorum -->|否| Wait[继续等待或终止失效提案]
    Quorum -->|是| Execute[锁内校验资产、收款账户、总额及发行上限]
    Execute --> Commit[原子记账、更新供应量、资产 active、提案成功]
    Commit --> Apps[可被应用声明支持并获取钱包授权]
    Commit --> Mint[后续 mint 仍走发行提案和当前策略]
```

所有事务写入失败整体回滚；创建成功不会直接产生可消费余额。首次发行与激活必须同时成功，不能只更新 active。

### 14.8 应用多积分接入流程

```mermaid
flowchart TD
    Register[注册应用，得到 app_id 和服务器密钥] --> Select[选择明确 point_id 及 collect 或 payouts]
    Select --> Config[保存应用积分支持配置]
    Config --> Grant[账户所有者确认匹配积分钱包授权]
    Grant --> Discover[应用调用 capabilities 查看有效能力]
    Discover --> Ready{支持配置和账户授权均就绪？}
    Ready -->|否| Fix[展示原因，补授权或处理限制]
    Fix --> Discover
    Ready -->|是| Mode{业务动作}
    Mode -->|collect| Intent[明确收款账户或资产默认账户，创建 payment-intent]
    Mode -->|payouts| Payout[明确付款账户和同积分收款清单，创建 payout]
    Intent --> Check[执行时重新检查 Point、支持版本、grant 和账户]
    Payout --> Check
    Check --> Ledger[通过对应支付或多签执行器原子记账]
```

### 14.9 资产生命周期与发行表关系

```mermaid
stateDiagram-v2
    [*] --> draft: 社区授权创建
    draft --> active: initial_allocation 审批及记账成功
    active --> suspended: 有权治理暂停
    suspended --> active: 有权治理恢复
    draft --> archived: 无余额及待处理业务，治理归档
    active --> archived: 满足零余额及全部清理条件
    suspended --> archived: 满足零余额及全部清理条件
    archived --> [*]
```

```mermaid
erDiagram
    points ||--|| point_issuers : issuance_config
    point_accounts ||--o| point_issuers : system_issuance_account
    points ||--o{ point_issuance_policies : policy_history
    point_issuance_policies ||--|{ point_issuance_signers : authorized_signers
    users ||--o{ point_issuance_signers : signer_identity
    point_issuance_policies ||--o{ point_issuances : binds_policy
    point_issuances ||--o{ point_issuance_approvals : collects
    point_issuance_signers ||--o{ point_issuance_approvals : approves
    point_transactions |o--o| point_issuances : books_once
    points ||--o{ point_payment_app_points : available_to_apps
```

图中发行策略及审批关系描述通用 policy 模式；既有 legacy_rice 发行继续由管理员短信验证流程授权，不能为迁移凭空创建多签批准记录。
