# 周任务查询与答复

Android 本地应用。通过 IMAP 查找周任务表，从 XLSX 匹配负责人，根据相关邮件素材起稿，在核对页确认回填内容和收件人，然后通过 SMTP 回复线程。账号授权码保存在 Android 安全存储，邮件头、草稿和素材索引保存在应用私有 SQLite 数据库。

## 构建

使用 Flutter 3.44 或更新版本、Dart 3.12、JDK 17、Android SDK 及 Flutter 模板指定的 NDK。首次构建需要访问 Flutter Android Maven 仓库、Google Maven、Maven Central 和 pub.dev。

```sh
flutter pub get --enforce-lockfile
flutter analyze
flutter test
flutter build apk --release
```

生成文件位于 `build/app/outputs/flutter-apk/app-release.apk`。默认使用 Android 调试证书签名，供安装验收。使用自己的签名密钥时，通过安全的构建环境提供 `WEEKLY_KEYSTORE`、`WEEKLY_STORE_PASSWORD`、`WEEKLY_KEY_ALIAS` 和 `WEEKLY_KEY_PASSWORD`。

此云工作区可执行：

```sh
source /workspace/weekly-task-tools/activate.sh
cd /workspace/weekly-task-assist
flutter analyze --no-pub
flutter test --no-pub
WEEKLY_ENGINE_REPO=/workspace/weekly-task-tools/engine-maven flutter build apk --release --no-pub
```

最后一行使用当前实例中从固定 Flutter 3.44 镜像提取的本地引擎库。普通 Android 开发环境可直接使用前一组构建命令。

## 邮箱与周表

| 邮箱 | IMAP（TLS 993） | SMTP（TLS 465） |
| --- | --- | --- |
| 网易企业邮箱 | `imap.qiye.163.com` | `smtp.qiye.163.com` |
| 网易 163 邮箱 | `imap.163.com` | `smtp.163.com` |
| 腾讯企业邮箱 | `imap.exmail.qq.com` | `smtp.exmail.qq.com` |
| 自定义 | 邮箱服务商提供的隐式 TLS 主机和端口 | 邮箱服务商提供的隐式 TLS 主机和端口 |

1. 在邮箱设置开启 IMAP 和 SMTP，生成客户端授权码。在手机「绑定企业邮箱」中填写。绑定校验不会发送测试邮件。
2. 绑定后进入首页，后台开始同步最近 21 天的邮件头。在顶部展开进度可取消或继续。点「检索邮件」先看周表，再看已索引的邮件素材。需要更早的邮件时点「扩大范围」。
3. 设置页会从最近至多 500 封已索引邮件中识别绑定邮箱的称呼。可勾选候选、补填姓名或别名后点「保存设置」。尚未配置姓名时也可直接导入 XLSX 查看任务，未匹配行附有设置入口。「设置 → 自动检索邮件」可选择每 15 分钟、每小时、每 6 小时或每天检索。Android 按网络与省电状态调度。
4. 本周表尚未到时，可在首页「指定周次」创建卡片记事。首次收到周表后可授权系统通知，点通知进入对应周的任务列表。
5. 在任务详情查找素材、起稿或直接写答复。支持从正文和常见 Office、文本附件提取素材。在详情或编辑页点「上传图片」，从手机多选照片并预览。图片随本周草稿保存。
6. 生成回填预览，核对各行、收件人和随信图片，确认发送后图片与填好的 XLSX 一同寄出。「导出回填表格」可把文件保存到手机选择的目录。绑定邮箱且同步到原始线程后可发送。

设置与归属修复和 S0-1 至 S0-5 的自测结果见[《0.2.2 变更及验收》](CHANGELOG-0.2.2.md)。

0.2.1 的性能实测条件和 S1–S10 的验收记录见[《0.2.1 变更及验收》](CHANGELOG-0.2.1.md)。

可用 `examples/week48-demo.xlsx` 离线验收。先将负责人设为「张锦涛」，导入后应看到 4 条任务，第 25 行默认追加，其余 3 行默认写入。

## 常见问题

- 邮箱拒绝认证时，核对邮箱完整地址、IMAP/SMTP 开关及客户端授权码。自定义服务器必须提供隐式 TLS。
- 找不到任务时，确认别名与表内负责人一致，并检查任务工作表的负责人列、进度列和表头或工作表名中的周次。
- 云附件链接失效时重新同步，或手动导入核对过的本地 XLSX。只有云周表时，应用下载后生成一份已填的 Excel 副本。
- SMTP 容量不足时，可移除较大的补充附件或导出回填表格。发送结果未知时，先在邮箱核对再处理，应用会阻止对同一工作簿和批次的重复发送。
- 已发送邮件显示「服务器未确认副本」时，先确认收件结果，再检查邮箱是否有可识别的已发送文件夹。SMTP 已确认的邮件不会因保存副本失败而再次发送。
