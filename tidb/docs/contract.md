# Giao diện nội bộ và quyền sở hữu file

Tài liệu này chốt ranh giới giữa ba phần: hạ tầng AWS, triển khai TiDB và vòng đời phiên lab. Mỗi file chỉ có một chủ sở hữu. Muốn đổi giao diện dưới đây thì sửa tài liệu này trước.

## Quyền sở hữu file

| Phần | File |
|---|---|
| Tích hợp (agent chính) | `terraform/terraform.tf`, `terraform/providers.tf`, `terraform/lab_config.tf`, `scripts/lab.py`, `scripts/tidblab/__init__.py`, `scripts/tidblab/common.py`, `scripts/tidblab/cli.py`, `tests/test_common.py`, `tests/test_cli.py`, `docs/contract.md`, `README.md`, `.gitignore` |
| AWS infrastructure | `terraform/variables.tf`, `terraform/locals.tf`, `terraform/network.tf`, `terraform/security.tf`, `terraform/iam_nodes.tf`, `terraform/nodes.tf`, `terraform/outputs.tf`, `terraform/templates/user_data.sh.tftpl`, `terraform/lab.auto.tfvars.example`, `terraform/examples/*.tfvars.example`, `terraform/tests/infra.tftest.hcl` |
| TiDB deployment | `terraform/tidb.tf`, `terraform/templates/topology.yaml.tftpl`, `terraform/tests/topology.tftest.hcl`, `scripts/tidblab/deploy.py`, `scripts/remote/tidb-lab-services.sh`, `scripts/remote/tiup-setup.sh`, `tests/test_deploy.py`, `tests/test_remote_services.py`, `docs/operations-tidb.md` |
| Cluster lifecycle | `terraform/lifecycle.tf`, `terraform/templates/stop-automation.yaml.tftpl`, `terraform/tests/lifecycle.tftest.hcl`, `scripts/tidblab/lifecycle.py`, `tests/test_lifecycle.py`, `docs/operations-lifecycle.md` |

Mọi đường dẫn tính từ `tidb/`.

## Terraform

Một root module duy nhất trong `tidb/terraform/`. Provider `hashicorp/aws` 6.46.0, `allowed_account_ids = [var.account_id]`, `region = var.region`, `default_tags` lấy `local.common_tags`.

Không dùng data source `aws_iam_policy_document`; viết policy bằng `jsonencode(...)` để `terraform test` với `mock_provider` chạy được. Mọi file `tests/*.tftest.hcl` tự khai báo `mock_provider "aws"`, `mock_provider "cloudflare"` và `override_data` cho các data source bên dưới.

### Do AWS infrastructure cung cấp

| Tên | Kiểu / ý nghĩa |
|---|---|
| `var.account_id` | string, 12 chữ số |
| `var.region` | string, mặc định `ap-northeast-1` |
| `var.name` | string, mặc định `tidb-lab`; tiền tố tên tài nguyên; `^[a-z][a-z0-9-]{2,20}$` |
| `var.roles` | `map(object)` theo vai trò `pd`, `tikv`, `tidb`, `tiflash`, `tiproxy` (xem bên dưới) |
| `local.name` | `var.name` |
| `local.common_tags` | map tag chung, gồm `Project = "tidb-lab"`, `ManagedBy = "terraform"` và `local.cluster_tag_key = var.name` |
| `local.cluster_tag_key` | `"TidbLabCluster"`; IAM điều kiện dựa trên tag này |
| `local.nodes` | `map(object({ role, index, instance_type, root_volume_gb, data_volume_gb }))`, khóa ổn định dạng `"<role>-<index>"` bắt đầu từ 1, ví dụ `pd-1`, `tikv-1`, `tidb-1` |
| `local.control_node_key` | `"tidb-1"`; node đặt TiUP |
| `aws_instance.node` | `for_each = local.nodes`; mỗi instance có tag `Name = "<name>-<key>"`, `Role`, `NodeKey`, và `TidbLabCluster` |
| `aws_security_group.cluster` | SG dùng chung cho mọi node |
| `data.aws_ssm_parameter.ubuntu_ami` | AMI Ubuntu 22.04 amd64 (chỉ dùng khi `var.ami_id == null`) |
| `data.aws_availability_zones.available` | AZ khả dụng |

`var.roles` mặc định:

```hcl
pd      = { count = 1, instance_type = "t3.medium", root_volume_gb = 20, data_volume_gb = 20 }
tikv    = { count = 1, instance_type = "t3.xlarge", root_volume_gb = 20, data_volume_gb = 100 }
tidb    = { count = 1, instance_type = "t3.large",  root_volume_gb = 20, data_volume_gb = 20 }
tiflash = { count = 0, instance_type = "r5.xlarge", root_volume_gb = 20, data_volume_gb = 100 }
tiproxy = { count = 0, instance_type = "t3.medium", root_volume_gb = 20, data_volume_gb = 20 }
```

Ổ dữ liệu gp3 mã hóa được user data mount tại **`/tidb-data`** (ext4, `noatime,nodelalloc`, `nofail`). User data không chứa bí mật và không cài TiUP.

### Do TiDB deployment cung cấp

| Tên | Kiểu / ý nghĩa |
|---|---|
| `var.tidb_version` | string, phiên bản LTS ghim, ví dụ `v8.5.0` |
| `var.pd_max_replicas` | number, mặc định 1 |
| `local.tiup_cluster_name` | tên cluster TiUP (`var.name`) |
| `local.topology_yaml` | topology TiUP render từ `local.nodes` và `aws_instance.node[*].private_ip`; `deploy_dir = /tidb-data/deploy`, `data_dir = /tidb-data/data` |

### Do cluster lifecycle cung cấp

| Tên | Kiểu / ý nghĩa |
|---|---|
| `var.session_duration_minutes` | number, mặc định 240 |
| `var.service_stop_timeout_seconds` | number, mặc định 600 |
| `local.lifecycle_config` | object; bắt buộc có `session_duration_minutes`, `service_stop_timeout_seconds`, `stop_document_name`, `schedule_group_name`, `scheduler_role_arn`, `automation_role_arn`, `session_parameter_name`, `lock_parameter_name`; được thêm khóa khác |

### Output `lab_config` (agent chính, `lab_config.tf`)

```json
{
  "schema_version": 1,
  "account_id": "123456789012",
  "region": "ap-northeast-1",
  "name": "tidb-lab",
  "tidb_version": "v8.5.0",
  "tiup_cluster_name": "tidb-lab",
  "control_node": "tidb-1",
  "nodes": {
    "pd-1": { "role": "pd", "instance_id": "i-...", "private_ip": "10.42.1.10", "instance_type": "t3.medium" }
  },
  "topology_yaml": "global: ...",
  "lifecycle": { "...": "local.lifecycle_config" }
}
```

## Script Python

Entry point `python3 scripts/lab.py <lệnh>` chạy từ `tidb/`. Chỉ dùng thư viện chuẩn Python 3.9+ và AWS CLI v2. Không dùng boto3.

`scripts/tidblab/common.py` (agent chính) cung cấp:

- `LabError(message, exit_code=1)`, `AwsCliError(LabError)` có `.error_code` (ví dụ `ParameterAlreadyExists`), `TimeoutError_(LabError)` với exit code 4.
- Exit code: 0 thành công, 1 lỗi, 2 sai cú pháp, 3 điều kiện tiên quyết chưa đạt (đang khóa, cluster chưa deploy), 4 hết thời gian chờ.
- `load_config(path=None) -> dict`: đọc file JSON, biến môi trường `TIDB_LAB_CONFIG`, hoặc `terraform output -json lab_config`.
- `aws(cfg, service, operation, *args, parse=True, timeout=120)`: gọi AWS CLI với `--region` từ config và `--output json`, trả về JSON đã parse (hoặc `None` khi output rỗng).
- `verify_account(cfg)`: dừng nếu `sts get-caller-identity` khác `cfg["account_id"]`.
- `instance_ids(cfg, roles=None) -> list[str]`, `node_keys(cfg, role=None) -> list[str]`, `control_instance_id(cfg) -> str`.
- `instance_states(cfg, ids) -> dict[id, state]`, `wait_instance_state(cfg, ids, state, timeout)`, `wait_ssm_online(cfg, ids, timeout)`.
- `ssm_run(cfg, instance_id, commands, timeout_seconds, comment="") -> SsmResult(status, exit_code, stdout, stderr)`; không raise khi lệnh thất bại, chỉ raise khi không gửi được lệnh hoặc vượt thời gian chờ.
- `log(msg)` ghi ra stderr kèm thời gian UTC. `now()` và `sleep()` là điểm thay thế cho test.
- `RUNNER(argv, timeout) -> subprocess.CompletedProcess`: biến module, test thay thế bằng fake.
- Hằng `SERVICES_SCRIPT = "/usr/local/bin/tidb-lab-services"`.

`scripts/tidblab/credentials.py` (deployment) quản lý mật khẩu `root` tại SSM `SecureString` `/tidb-lab/<name>/root-password`. `deploy` gọi `ensure_root_password(cfg, remote)` sau khi TiDB chạy và trước khi bật TiProxy. Không gửi mật khẩu gốc tới node; chỉ gửi hash `mysql_native_password`.

`scripts/tidblab/cli.py` (agent chính) nạp `credentials.register(subparsers)`, `deploy.register(subparsers)` và `lifecycle.register(subparsers)`. Mỗi `register` thêm subcommand và gọi `parser.set_defaults(func=handler, mutates=bool)`. `handler(cfg, args) -> int`. CLI gọi `verify_account` trước mọi lệnh có `mutates=True`.

Lệnh:

| Lệnh | Chủ sở hữu |
|---|---|
| `start`, `stop`, `status` | lifecycle |
| `deploy`, `scale-out`, `check`, `topology`, `tunnel`, `tunnel-dashboard`, `tunnel-grafana`, `root-password` | deployment |

## Script dịch vụ trên node điều khiển

TiDB deployment cài `scripts/remote/tidb-lab-services.sh` vào `/usr/local/bin/tidb-lab-services` trên `tidb-1` trong lúc `deploy`. Script chạy dưới quyền root (SSM Run Command), tự chuyển sang user sở hữu TiUP.

| Lệnh | Hành vi | Exit code |
|---|---|---|
| `tidb-lab-services start [--step-timeout N]` | start theo vai trò: pd → tikv → tiflash → tidb → tiproxy, mỗi bước có timeout | 0 ok, 3 chưa deploy, khác 0 là lỗi |
| `tidb-lab-services stop [--step-timeout N]` | stop ngược lại: tiproxy → tidb → tiflash → tikv → pd | 0 ok, 3 chưa deploy, khác 0 là lỗi |
| `tidb-lab-services status` | in `tiup cluster display` | 0 ok, 3 chưa deploy |

Lifecycle gọi script này qua `common.ssm_run` khi start và qua `aws:runCommand` trong SSM Automation khi stop. Nếu file không tồn tại, lifecycle coi là cluster chưa deploy và vẫn tiếp tục dừng EC2.

## Kiểm tra cục bộ

- `terraform fmt -check -recursive`, `terraform init -backend=false`, `terraform validate`, `terraform test` trong `tidb/terraform/`.
- `python3 -m unittest discover -s tests -t .` trong `tidb/`.
- `shellcheck` cho mọi file `.sh` và `.tftpl` shell.
