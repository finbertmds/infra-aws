# 09. Chạy thử Glue job ở dev

Chạy tay 4 dataset mẫu qua Step Functions, với TiDB lab (`infra-aws/tidb`). Mọi lệnh chạy từ thư mục `glue/`, trong cùng một terminal (zsh/bash).

## 1. Điều kiện

- Đã apply `glue` (dev, `tidb_tls = false`), `tidb` và [`data-platform-network`](../../data-platform-network/README.md) (link `glue-tidb`).
- Đã mở tunnel tới TiDB ở cổng local 14000 và chạy `scripts/init_tidb_dev.py` để tạo schema, user và secret: [08 §5](08_deployment_guide.md).
- Trigger tự động đang tắt (`enable_triggers = false`), nếu không upload file sẽ tự chạy job.

## 2. Khai báo biến và hàm

```bash
export AWS_REGION=ap-northeast-1
TF=infra/environments/dev
BUCKET="$(terraform -chdir=$TF output -raw data_bucket)"
SFN="$(terraform -chdir=$TF output -raw state_machine_arn)"
echo "$BUCKET" "$SFN"
```

- `start_job <dataset> <glue job> <key> <version> <trigger> [force_rerun]`
- `run_event <dataset> <glue job> <file trong sample_data/<dataset>/input>`

```bash
start_job() {
  E="$(aws stepfunctions start-execution --state-machine-arn "$SFN" \
    --input "{\"dataset\":\"$1\",\"job_name\":\"$2\",\"s3_key\":\"$3\",\"s3_version_id\":\"$4\",\"trigger\":\"$5\",\"force_rerun\":\"${6:-false}\"}" \
    --query executionArn --output text)"; echo "$E"
}
run_event() {
  local k="raw/$1/$3" v
  aws s3 cp "sample_data/$1/input/$3" "s3://$BUCKET/$k" || return 1
  v="$(aws s3api head-object --bucket "$BUCKET" --key "$k" --query VersionId --output text)" || return 1
  start_job "$1" "$2" "$k" "$v" event
}
job_status() { aws stepfunctions describe-execution --execution-arn "$E" --query '[status,error,cause]'; }
```

### Chọn `trigger`

| `trigger` | File được nạp |
|---|---|
| `event` | Đúng file `s3_key` + `s3_version_id` |
| `schedule`, `manual` | **Mọi file chưa xử lý** trong `raw/<dataset>/`; `s3_key` bị bỏ qua. Kèm `force_rerun = "true"` thì nạp lại tất cả |

Muốn nạp một file cụ thể thì dùng `event`, kể cả khi chạy tay.

## 3. Chạy job

Chạy từng job. Sau mỗi job, gọi `job_status` tới khi hết `RUNNING`.

`ms_line_col` (Python Shell):

```bash
run_event ms_line_col dataint-dev-ms-line-col MS_LINE_COL_20261217090000.tsv
```

`ms_calendar_tenpo` (Python Shell):

```bash
run_event ms_calendar_tenpo dataint-dev-ms-calendar-tenpo MS_CALENDAR_TENPO_20261217090000.csv
```

`customer_ri` (Spark, cần HMAC key trong secret):

```bash
run_event customer_ri dataint-dev-customer-ri CustomerRI_20261217090000.csv
```

`pos_transaction` (Spark Flex, chạy theo lịch nên tự tìm file; có thể phải chờ lâu mới bắt đầu):

```bash
aws s3 cp sample_data/pos_transaction/input/ "s3://$BUCKET/raw/pos_transaction/" --recursive --exclude "*_003_*"
```

```bash
start_job pos_transaction dataint-dev-pos-transaction none none schedule
```

Không upload `SFFS0100_003_*.dat` cùng hai file kia: file này cố ý chứa dữ liệu lỗi và làm cả batch thất bại.

## 4. Kiểm tra kết quả

Qua tunnel, nhập mật khẩu `root` của TiDB khi được hỏi:

```bash
.venv/bin/python -c 'import pymysql,getpass
c=pymysql.connect(host="127.0.0.1",port=14000,user="root",password=getpass.getpass(),database="dataint").cursor()
c.execute("select dataset,status,total_records,success_records,error_records,error_code from etl_batch_history order by started_at desc limit 8"); print(*c.fetchall(),sep="\n")
for t in ("ms_line_col","ms_calendar_tenpo","customer_ri","tr_journal_pos","dm_sales_day"): c.execute("select count(*) from "+t); print(t,c.fetchone()[0])'
```

Kết quả với dữ liệu mẫu, database mới:

| Dataset | Tổng | Hợp lệ | Lỗi | Số dòng ở bảng đích |
|---|---|---|---|---|
| `ms_line_col` | 4 | 4 | 0 | 4 |
| `ms_calendar_tenpo` | 25 | 20 | 5 | 19 |
| `customer_ri` | 106 | 101 | 5 | 100 |
| `pos_transaction` | 8 | 8 | 0 | `tr_journal_pos` 7, `dm_sales_day` 4 |

Dòng lỗi là cố ý và nằm dưới ngưỡng `max_error_rate`, nên batch vẫn `SUCCESS`. Dòng trùng key trong cùng file chỉ giữ một.

## 5. Thử chống trùng và lỗi

- **Chống trùng:** gọi lại `start_job` với cùng key và version, batch mới phải là `SKIPPED`. Đừng dùng lại `run_event`, vì upload lại tạo version mới và file sẽ được nạp như file mới.
- **Batch thất bại:** lệnh sau phải `FAILED`, bảng `ms_line_col` giữ nguyên dữ liệu cũ và SNS gửi cảnh báo (nếu đã đăng ký email):

  ```bash
  run_event ms_line_col dataint-dev-ms-line-col MS_LINE_COL_20261217100000.tsv
  ```

- **Nạp lại file đã `SUCCESS`:** `start_job <dataset> <job> <key> <version> event true`.

## 6. Khi job lỗi

| Dấu hiệu | Kiểm tra |
|---|---|
| Timeout khi gọi Secrets Manager hoặc S3 | VPC endpoint của Glue |
| Timeout khi kết nối TiDB | TiDB có đang chạy trên `tidb-1` không; link `glue-tidb`; SG hai phía |
| `Access denied for user` | Chạy lại `scripts/init_tidb_dev.py` để đổi mật khẩu và cập nhật secret |
| `HMAC_KEY_MISSING` | Secret HMAC còn trống: chạy script trên với `--hmac-secret-id` |
| Mọi dòng đều lỗi (`only 0 valid rows`) | Xem lý do từng dòng: `SELECT column_name, error_code, COUNT(*) FROM etl_error_detail GROUP BY 1, 2` |
| Mã lỗi khác | [06_operation_design.md](06_operation_design.md) |

## 7. Xóa môi trường dev

**Không khôi phục được:** mọi file trong hai bucket data và etl bị xóa, kể cả version cũ (dev đặt `force_destroy_buckets = true`). Dữ liệu trong TiDB thuộc stack `tidb`, không bị ảnh hưởng.

1. Kiểm tra không còn workflow nào đang chạy (`$SFN` ở mục 2; kết quả phải là `[]`):

   ```bash
   aws stepfunctions list-executions --region ap-northeast-1 --state-machine-arn "$SFN" --status-filter RUNNING --query 'executions[].name'
   ```

2. Destroy stack [`data-platform-network`](../../data-platform-network/README.md) **trước**, nếu còn link `glue-tidb`. Lệnh này xóa cả các link khác của stack; chỉ muốn bỏ Glue thì đặt `glue = null` trong tfvars của stack đó rồi apply.

   ```bash
   terraform -chdir=../data-platform-network/terraform destroy
   ```

3. Destroy Glue. Xem danh sách tài nguyên rồi gõ `yes`:

   ```bash
   terraform -chdir=infra/environments/dev destroy
   ```

4. Xóa hẳn secret. AWS giữ secret 30 ngày sau destroy; nếu tạo lại dev trong thời gian đó mà không xóa hẳn, `apply` sẽ lỗi trùng tên:

   ```bash
   for s in dataint-dev/tidb/etl-loader dataint-dev/etl/pii-hmac-key; do aws secretsmanager delete-secret --region ap-northeast-1 --secret-id "$s" --force-delete-without-recovery; done
   ```

5. Liệt kê log group do Glue tự tạo, Terraform không quản lý:

   ```bash
   aws logs describe-log-groups --region ap-northeast-1 --query "logGroups[?contains(logGroupName,'dataint-dev')].logGroupName" --output text | tr '\t' '\n'
   ```

   Xóa từng nhóm không cần nữa:

   ```bash
   aws logs delete-log-group --region ap-northeast-1 --log-group-name "<tên log group>"
   ```

6. Kiểm tra đã sạch (không in ra gì):

   ```bash
   terraform -chdir=infra/environments/dev state list
   ```

Giữ lại bucket state của `infra/bootstrap`: chi phí rất nhỏ, cần cho lần deploy sau, và có `prevent_destroy` nên Terraform từ chối xóa. KMS key được lên lịch xóa sau 30 ngày, không cần làm gì thêm.

Muốn tạo lại: `./scripts/deploy.sh --environment dev --apply`, apply lại `data-platform-network` với ID mới, rồi làm từ mục 1.
