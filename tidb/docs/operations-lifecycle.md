# Vận hành phiên lab: start, stop, status

Tài liệu này mô tả cách phiên lab 4 giờ hoạt động, các lỗi có thể gặp, quyền IAM người vận hành cần và quy trình kiểm chứng trên AWS bằng phiên rút ngắn.

> **Trạng thái kiểm chứng:** các hành vi dưới đây mới được kiểm tra **cục bộ** (unit test với AWS giả lập trong `tests/test_lifecycle.py`, `terraform test` với `mock_provider`). Chưa chạy trên AWS thật. Hãy làm mục "Kiểm chứng trên AWS bằng phiên rút ngắn" trước khi tin vào cơ chế tự tắt.

Mọi lệnh chạy từ thư mục `tidb/`:

```bash
python3 scripts/lab.py start   [--duration-minutes N] [--timeout 1800] [--lock-wait 60]
python3 scripts/lab.py stop    [--timeout 1800] [--lock-wait 120]
python3 scripts/lab.py status
```

Exit code: `0` thành công, `1` lỗi, `2` sai tham số, `3` điều kiện tiên quyết chưa đạt (khóa đang bị giữ, sắp hết phiên, đang có automation dừng chạy), `4` hết thời gian chờ.

## Thành phần

| Thành phần | Tên mặc định (`name = tidb-lab`) | Ai tạo |
|---|---|---|
| SSM Automation document dừng cụm | `tidb-lab-stop-cluster` | Terraform (`lifecycle.tf`) |
| IAM role cho Automation | `tidb-lab-stop-automation` | Terraform |
| IAM role cho Scheduler | `tidb-lab-session-scheduler` | Terraform |
| Schedule group | `tidb-lab-sessions` | Terraform |
| Schedule một lần của từng phiên | `tidb-lab-stop-<session_id>` | `lab.py start` |
| Tham số trạng thái phiên | `/tidb-lab/tidb-lab/session` | `lab.py` |
| Tham số khóa | `/tidb-lab/tidb-lab/lock` | `lab.py` |

Terraform không quản lý giá trị hai tham số SSM; IAM chỉ cho phép thao tác đúng hai ARN này. Biến Terraform: `session_duration_minutes` (mặc định 240, cho phép 15–720) và `service_stop_timeout_seconds` (mặc định 600, cho phép 60–3600).

## Phiên hoạt động thế nào

### `start`

1. CLI kiểm tra tài khoản AWS (`sts get-caller-identity`) khớp `account_id`.
2. Lấy khóa: `ssm put-parameter` **không** có `--overwrite`, nên chỉ một tiến trình tạo được tham số khóa.
3. Nếu đang có automation dừng cụm chạy (`describe-automation-executions`) thì dừng với exit 3: chờ nó xong rồi start lại. Việc này tránh bật máy đúng lúc lịch tự tắt đang tắt chúng.
4. Đọc tham số phiên:
   - **Phiên còn hiệu lực** (`state = active`, hạn tắt ở tương lai): dùng lại nguyên phiên, **không gia hạn**; `--duration-minutes` bị bỏ qua. Nếu còn dưới 2 phút thì từ chối (exit 3) vì cụm sắp bị tắt.
   - **Không có phiên còn hiệu lực**: tạo phiên mới, id dạng `20261204T101500Z-a1b2c3`, hạn tắt = bây giờ + `session_duration_minutes`. `--duration-minutes N` chỉ được rút ngắn (5 ≤ N ≤ giá trị cấu hình); vượt quá là exit 2.
5. Tạo schedule EventBridge Scheduler một lần trong group của lab: `at(yyyy-mm-ddThh:mm:ss)` theo UTC, `FlexibleTimeWindow OFF`, `ActionAfterCompletion DELETE`, target `arn:aws:scheduler:::aws-sdk:ssm:startAutomationExecution` với `{"DocumentName": ..., "Parameters": {"SessionId": [id]}}`. Phiên dùng lại mà mất schedule thì tạo lại với **cùng** hạn tắt.
6. Xác nhận bằng `get-schedule` (trạng thái `ENABLED`, biểu thức đúng). **Nếu tạo hoặc xác nhận lịch thất bại thì không bật EC2**, exit khác 0.
7. Ghi tham số phiên `{session_id, started_at, deadline, duration_minutes, schedule_name, state: "active"}`.
8. Chỉ lúc này mới chờ các máy đang `stopping` dừng hẳn rồi `ec2 start-instances`.
9. Chờ EC2 `running` và SSM agent `Online`, rồi chạy `tidb-lab-services start` trên `tidb-1` qua SSM Run Command (PD → TiKV → TiDB). Nếu script chưa được cài (chưa `deploy`) thì in hướng dẫn chạy `python3 scripts/lab.py deploy`; đây không phải lỗi của `start`.
10. Nhả khóa (luôn luôn, kể cả khi lỗi).

`--timeout` giới hạn tổng thời gian chờ của mọi bước. Bất kỳ lỗi nào **sau** bước 6 đều để nguyên schedule: cụm vẫn tự tắt đúng hạn. Thông báo lỗi ghi rõ tên schedule và hạn tắt.

### Hết phiên (tự tắt)

Scheduler gọi `ssm:StartAutomationExecution` cho document `tidb-lab-stop-cluster` với `SessionId` của phiên. Document chạy:

1. `CheckSession` (`aws:executeScript`, Python 3.11): quyết định có dừng hay không (xem "Chống lịch cũ").
2. `GetControlState` + `ControlRunning`: nếu `tidb-1` không ở trạng thái `running` thì bỏ qua bước dừng dịch vụ.
3. `StopServices` (`aws:runCommand`, `AWS-RunShellScript`): `tidb-lab-services stop --step-timeout N` với N = `service_stop_timeout_seconds / 5` (tối thiểu 30 giây); tổng thời gian giới hạn bởi `executionTimeout`. Bước này `onFailure: Continue`, `isCritical: false`: lỗi hoặc timeout không chặn bước sau. Nếu script không tồn tại thì chỉ in "not deployed".
4. `StopInstances` (`aws:changeInstanceState`, `desiredState: stopped`) cho **mọi** instance id (được render vào document khi `terraform apply`), `timeoutSeconds 900`, `maxAttempts 3`. EBS được giữ nguyên.

Schedule tự xóa sau khi gọi target (`ActionAfterCompletion DELETE`).

### `stop` (thủ công)

1. Lấy khóa (chờ tối đa `--lock-wait` giây, mặc định 120).
2. Nếu mọi máy đã `stopped`: dọn schedule của phiên (nếu còn), đánh dấu phiên `ended`, exit 0 với thông báo "already stopped". Gọi lại lần nữa vẫn exit 0 và không gọi API thay đổi nào.
3. Ngược lại chạy **cùng document** như tự tắt, với `SessionId` = phiên hiện tại (hoặc `manual` nếu không có phiên), chờ tối đa `service_stop_timeout_seconds + 900` giây (trong giới hạn `--timeout`).
4. Fallback: nếu automation không khởi chạy được, thất bại, quá thời gian, hoặc còn máy chưa vào `stopping/stopped`, gọi thẳng `ec2 stop-instances` cho các máy chưa dừng.
5. Chờ **mọi** máy `stopped`. Chỉ sau khi xác nhận mới xóa schedule (bỏ qua `ResourceNotFoundException`) và đánh dấu phiên `ended`.
6. Nếu hết `--timeout` mà còn máy chưa `stopped`: exit 4, **giữ nguyên schedule** và phiên `active`, để lịch tự tắt vẫn còn hiệu lực. Chạy `stop` lại hoặc kiểm tra EC2 console.

### `status`

In theo từng node: khóa node, vai trò, instance id, trạng thái EC2, private IP, SSM ping (`online` / `-`), đánh dấu node điều khiển. Sau đó in phiên (id, thời điểm bắt đầu, hạn tắt, thời gian còn lại hoặc đã quá hạn bao lâu), schedule (`ENABLED at(...)` hoặc "not found"), và người đang giữ khóa nếu có. `status` chỉ đọc; CLI vẫn kiểm tra tài khoản trước khi chạy.

## Chống lịch cũ tác động phiên mới

Bước `CheckSession` của document áp dụng quy tắc:

| Tình huống | Kết quả |
|---|---|
| `SessionId = manual` | Dừng |
| Tham số phiên không có / không đọc được / không phải JSON | Dừng (an toàn: không bao giờ chặn việc tắt vì lỗi đọc) |
| `session_id` trong tham số **bằng** `SessionId` | Dừng (lịch của phiên hiện tại luôn dừng, bất kể state) |
| Khác id, phiên kia **không** `active` | Dừng |
| Khác id, phiên kia `active` nhưng hạn tắt đã qua hoặc không đọc được | Dừng |
| Khác id, phiên kia `active` và hạn tắt **còn ở tương lai** | **Bỏ qua** (bước `SkipStaleSchedule`) |

Bỏ qua là an toàn vì phiên mới đó luôn có schedule riêng đã được xác nhận trước khi bật EC2. Nếu bước `CheckSession` tự nó lỗi, document đi thẳng sang dừng cụm.

## Khóa chống thao tác đồng thời

- Giá trị khóa: `{owner, host, pid, command, token, acquired_at}`.
- `start` chờ khóa tối đa `--lock-wait` (mặc định 60 giây), `stop` 120 giây, thử lại mỗi 5 giây; hết hạn thì exit 3 và in người giữ khóa.
- Khóa cũ hơn `lock_ttl_seconds` (3600 giây, lớn hơn `--timeout` mặc định) hoặc có nội dung hỏng được coi là **stale**: in cảnh báo, xóa và lấy lại.
- Nhả khóa chỉ khi `token` còn là của mình.
- Lịch tự tắt **không** lấy khóa: tự tắt không bao giờ bị chặn bởi một lệnh treo trên laptop.
- Xóa thủ công khi chắc chắn không còn tiến trình nào chạy: `aws ssm delete-parameter --name /tidb-lab/tidb-lab/lock`.

## Các tình huống lỗi

| Tình huống | Hành vi |
|---|---|
| Không tạo/xác nhận được schedule (thiếu quyền, throttling) | Không bật EC2, exit 1. Có thể còn sót schedule nếu tạo được mà không đọc lại được; nó chỉ dừng cụm vốn đang tắt. |
| EC2 không `running` / SSM không `Online` trong `--timeout` | Exit 4. Schedule giữ nguyên; cụm sẽ tự tắt đúng hạn. |
| `tidb-lab-services start` thất bại | Exit 1, in stdout/stderr cuối. Schedule giữ nguyên. |
| Chưa `deploy` (script không có hoặc trả 3) | Exit 0 kèm hướng dẫn chạy `deploy`. |
| `start` khi automation dừng đang chạy | Exit 3; chờ xong rồi start lại. |
| `start` khi còn < 2 phút đến hạn tắt | Exit 3; chờ cụm dừng rồi start lại (sẽ là phiên mới). |
| Dừng dịch vụ quá thời gian / lỗi | Document vẫn dừng EC2; `stop` thủ công còn fallback `stop-instances`. |
| Automation lỗi, bị từ chối hoặc treo | `stop` gọi thẳng `ec2 stop-instances`. |
| Máy không về `stopped` trong `--timeout` | `stop` exit 4, giữ schedule và phiên `active`. |
| `stop` thủ công trùng lúc lịch tự tắt chạy | An toàn: `StopInstances` trên máy `stopping/stopped` không lỗi; schedule đã bị Scheduler xóa thì `ResourceNotFoundException` được bỏ qua; `stop` exit 0 khi mọi máy `stopped`. |
| Hai người chạy `start`/`stop` cùng lúc | Người đến sau chờ khóa rồi exit 3. |
| Laptop mất mạng / Ctrl-C giữa `start` | Schedule đã có từ trước khi bật EC2, cụm vẫn tự tắt. Khóa còn lại sẽ bị coi là stale sau 1 giờ (hoặc xóa tay). |
| Phụ thuộc AWS | Cơ chế tự tắt dựa vào EventBridge Scheduler, SSM Automation và IAM. Nếu role/policy bị sửa hoặc dịch vụ gặp sự cố, cụm có thể không tự tắt: hãy kiểm tra `status` sau phiên. |

## Quyền IAM người vận hành cần

Terraform xuất policy tối thiểu ở output `operator_policy_json` (không gắn vào đâu):

```bash
terraform -chdir=terraform output -raw operator_policy_json > /tmp/tidb-lab-operator.json
```

Nội dung chính:

- `sts:GetCallerIdentity`.
- `ec2:DescribeInstances`, `ec2:DescribeInstanceStatus`, `ssm:DescribeInstanceInformation`, `ssm:DescribeAutomationExecutions`, `ssm:GetCommandInvocation`, `ssm:ListCommandInvocations`.
- `ec2:StartInstances`, `ec2:StopInstances` chỉ trên instance có tag `TidbLabCluster = <name>`.
- `scheduler:CreateSchedule/GetSchedule/DeleteSchedule` trên `schedule/<group>/<name>-stop-*`.
- `iam:PassRole` cho role Scheduler (điều kiện `iam:PassedToService = scheduler.amazonaws.com`) và role Automation (`ssm.amazonaws.com`).
- `ssm:StartAutomationExecution` trên document dừng cụm; `ssm:GetAutomationExecution`.
- `ssm:SendCommand` trên các instance của cụm và document `AWS-RunShellScript`.
- `ssm:GetParameter/PutParameter/DeleteParameter` trên đúng hai tham số phiên và khóa.
- `ssm:StartSession` tới `tidb-1` cho SQL/Grafana và các node PD cho TiDB Dashboard, với `AWS-StartPortForwardingSession`. Quyền `ssm:TerminateSession` và `ssm:ResumeSession` áp dụng cho session của chính mình.

Các lệnh `deploy`/`scale-out` có thể cần thêm quyền (xem `docs/operations-tidb.md`). `terraform apply` cần quyền quản trị rộng hơn, không nằm trong policy này.

Role Automation chỉ có: `ec2:StopInstances` trên instance mang tag cụm, `ec2:Describe*` cần thiết, `ssm:SendCommand` trên `tidb-1` + `AWS-RunShellScript`, đọc kết quả lệnh và `ssm:GetParameter` trên tham số phiên. Role Scheduler chỉ có `ssm:StartAutomationExecution` trên document và `iam:PassRole` cho role Automation.

## Kiểm chứng trên AWS bằng phiên rút ngắn

Mục tiêu: xác nhận lịch tự tắt dừng toàn bộ EC2 và dữ liệu còn sau stop/start. Cần cụm đã `terraform apply` và `deploy`. Mất khoảng 40 phút.

1. Bắt đầu phiên 20 phút:

   ```bash
   python3 scripts/lab.py start --duration-minutes 20
   python3 scripts/lab.py status      # ghi lại session id, deadline, schedule ENABLED
   ```

2. Mở tunnel SQL (lệnh `tunnel`, xem `docs/operations-tidb.md`) và ghi một dòng:

   ```sql
   CREATE DATABASE IF NOT EXISTS labcheck;
   CREATE TABLE IF NOT EXISTS labcheck.t (id INT PRIMARY KEY, note VARCHAR(64), at DATETIME);
   INSERT INTO labcheck.t VALUES (1, 'before-auto-stop', NOW());
   ```

3. Kiểm tra start lặp lại không gia hạn: chạy `python3 scripts/lab.py start` lần nữa; `status` phải cho cùng session id và deadline.
4. **Không** chạy `stop`. Đóng tunnel và chờ qua hạn tắt. Theo dõi:

   ```bash
   python3 scripts/lab.py status      # sau deadline: schedule "not found", các node stopping -> stopped
   aws ssm describe-automation-executions --region <region> \
     --filters Key=DocumentNamePrefix,Values=tidb-lab-stop-cluster --max-results 5
   ```

   Kết quả mong đợi: một execution `Success` với `SessionId` của phiên, bước `StopServices` thành công (hoặc lỗi nhưng `StopInstances` vẫn chạy), mọi node `stopped`. EBS vẫn còn trong EC2 console → Volumes.
5. Gọi `python3 scripts/lab.py stop`: phải exit 0 với "already stopped" (idempotent). Gọi lần nữa cũng exit 0.
6. Bật lại và đọc dòng dữ liệu:

   ```bash
   python3 scripts/lab.py start --duration-minutes 20   # phiên mới, id mới
   ```

   ```sql
   SELECT * FROM labcheck.t WHERE id = 1;   -- phải thấy 'before-auto-stop'
   ```

7. Kiểm tra stop thủ công trùng lịch tự tắt: để phiên ở bước 6 chạy tới sát hạn (khoảng 1 phút trước deadline), chạy `python3 scripts/lab.py stop`. Bất kể automation nào chạy trước, lệnh phải exit 0, mọi node `stopped`, schedule không còn và phiên `ended`.
8. Kiểm tra fallback (tùy chọn): trong một phiên ngắn, tạm đổi tên `/usr/local/bin/tidb-lab-services` trên `tidb-1` hoặc làm dịch vụ treo, rồi `stop`: các node vẫn phải `stopped`. Khôi phục file sau đó.
9. Dọn: `DROP DATABASE labcheck;` ở phiên kế tiếp nếu muốn.

Ghi lại kết quả (thời điểm, session id, execution id) vào ghi chú vận hành. Đến khi các bước trên đạt, coi cơ chế tự tắt là **chưa được kiểm chứng trên AWS**.
