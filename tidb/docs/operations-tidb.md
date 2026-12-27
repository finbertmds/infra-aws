# Vận hành TiDB trên lab

Tài liệu cho phần triển khai TiDB: deploy, kiểm tra, truy cập SQL, scale-out/scale-in, TiFlash và TiProxy. Phần bật/tắt phiên lab (`start`, `stop`, `status`) nằm trong [operations-lifecycle.md](operations-lifecycle.md). Giao diện giữa các phần: [contract.md](contract.md).

Mọi lệnh chạy từ thư mục `tidb/`. Lệnh có thay đổi (`deploy`, `scale-out`, `check`) kiểm tra tài khoản AWS trước khi chạy.

## Tóm tắt

| Lệnh | Việc làm | Gọi AWS |
|---|---|---|
| `python3 scripts/lab.py topology` | In topology TiUP do Terraform render | Không |
| `python3 scripts/lab.py deploy` | Cài TiUP, deploy cluster lần đầu, start dịch vụ, kiểm tra | Có (SSM) |
| `python3 scripts/lab.py check` | `tidb-lab-services status`, PD `max-replicas`, số store | Có (SSM) |
| `python3 scripts/lab.py scale-out --nodes tikv-2,tikv-3` | Đưa node EC2 mới vào cluster bằng TiUP | Có (SSM) |
| `python3 scripts/lab.py tunnel [--exec] [--local-port N]` | In (hoặc chạy) lệnh SSM port forwarding tới TiDB port 4000 | Chỉ khi `--exec` |
| `python3 scripts/lab.py tunnel-dashboard [--exec] [--local-port N] [--pd-node KEY]` | Mở TiDB Dashboard trên cổng PD 2379 | Chỉ khi `--exec` |
| `python3 scripts/lab.py tunnel-grafana [--exec] [--local-port N]` | Mở Grafana trên cổng 3000 của `tidb-1` | Chỉ khi `--exec` |

Exit code: 0 thành công, 1 lỗi, 2 sai tham số, 3 điều kiện chưa đạt (EC2 chưa chạy, cluster chưa deploy), 4 hết thời gian chờ.

## Cách triển khai hoạt động

- TiUP đặt trên node điều khiển `tidb-1`, chạy dưới user `ubuntu` (`/home/ubuntu/.tiup/bin/tiup`). Không cần máy quản trị riêng, laptop không SSH vào node nào; mọi lệnh đi qua SSM Run Command.
- TiUP cần SSH giữa các node qua private IP. Khóa `ed25519` được **tạo ngay trên `tidb-1`** tại `/home/ubuntu/.ssh/tidb_lab_ed25519`. Chỉ khóa công khai được gửi tới `authorized_keys` của user `ubuntu` trên từng node. Khóa riêng không rời node, không nằm trong Terraform, state, user data hay output.
- Topology dùng private IP, `deploy_dir = /tidb-data/deploy`, `data_dir = /tidb-data/data` (ổ dữ liệu gp3 mã hóa, giữ qua stop/start). TiUP tạo user hệ thống `tidb` trên mỗi node. Đặt `enable_monitoring = true` để thêm Prometheus, NgMonitoring và Grafana trên `tidb-1`.
- Phiên bản TiDB ghim bằng biến Terraform `tidb_version` (mặc định `v8.5.0`). Đổi phiên bản trên cluster đã deploy là việc nâng cấp (`tiup cluster upgrade`), không làm bằng `deploy`.
- `deploy` cài `/usr/local/bin/tidb-lab-services` và `/etc/tidb-lab/services.env` trên `tidb-1`. Lifecycle gọi script này khi start/stop phiên:
  - `tidb-lab-services start` khởi động theo vai trò pd → tikv → tiflash → tidb → tiproxy → prometheus → grafana, bỏ qua vai trò không có, dừng ở bước lỗi đầu tiên. TiUP quản lý NgMonitoring cùng Prometheus.
  - `tidb-lab-services stop` dừng theo thứ tự ngược lại; bước lỗi hoặc hết giờ không chặn các bước sau, exit khác 0 ở cuối để lifecycle biết (EC2 vẫn bị dừng).
  - Mỗi bước có `--step-timeout` (mặc định 300 giây).
- Log đầy đủ của từng bước nằm ở `/home/ubuntu/tidb-lab/logs/` trên `tidb-1`. Output SSM chỉ giữ khoảng 24 KB nên lệnh chỉ in phần cuối log.

## Deploy lần đầu

Điều kiện: `terraform apply` đã chạy, phiên lab đang bật và mọi node đã online trong SSM.

```bash
python3 scripts/lab.py start          # bật phiên (lifecycle)
python3 scripts/lab.py topology       # xem topology sẽ deploy
python3 scripts/lab.py deploy
```

Nếu có node chưa ở trạng thái `running` hoặc SSM agent chưa online, `deploy` dừng với exit code 3 và nhắc chạy `start`.

Các bước của `deploy`:

1. Tạo khóa SSH trên `tidb-1` nếu chưa có, in khóa công khai.
2. Thêm khóa công khai vào `authorized_keys` trên mọi node (không thêm trùng).
3. Cài TiUP từ `https://tiup-mirrors.pingcap.com/install.sh`, cài/cập nhật component `cluster` và `ctl:<tidb_version>`. Node cần đi ra Internet qua HTTPS.
4. Ghi topology vào `/home/ubuntu/tidb-lab/topology.yaml`.
5. Cài `tidb-lab-services` và file cấu hình.
6. Nếu `tiup cluster display` chưa thấy cluster: chạy `tiup cluster check --apply` (cảnh báo trên máy lab nhỏ được bỏ qua) rồi `tiup cluster deploy`. Nếu cluster đã có, bỏ qua và in thông báo.
7. Khởi động PD, TiKV, TiFlash và TiDB. TiProxy chưa chạy ở bước này.
8. Nếu `root` chưa có mật khẩu: sinh mật khẩu, lưu vào SSM rồi đặt trong TiDB. Nếu đã có, giữ nguyên. Lần đầu bước này cài `mysql-client-core-8.0` trên `tidb-1`.
9. `tidb-lab-services start`, bật nốt TiProxy và monitoring.
10. `tiup cluster display` và so `replication.max-replicas` của PD với topology.

Chạy lại `deploy` an toàn: khóa, TiUP, file và cluster đã có đều được giữ. `deploy` không thêm node mới vào cluster đã tồn tại; dùng `scale-out`.

Nếu bước 8 lỗi, `deploy` dừng trước khi bật TiProxy; chạy lại `deploy` để tiếp tục với cùng mật khẩu đã lưu. Xem [Mật khẩu root](#mật-khẩu-root).

## Kiểm tra cluster

```bash
python3 scripts/lab.py check
```

In `tiup cluster display`, giá trị PD `max-replicas` và số store PD đang quản lý (TiFlash cũng là store). Exit code 3 nếu cluster chưa deploy, 1 nếu `max-replicas` khác topology.

Chạy lệnh TiUP thủ công trên `tidb-1`:

```bash
aws ssm start-session --target <instance-id của tidb-1> --region ap-northeast-1
sudo -iu ubuntu
~/.tiup/bin/tiup cluster display tidb-lab
~/.tiup/bin/tiup ctl:v8.5.0 pd -u http://<IP PD>:2379 config show replication
~/.tiup/bin/tiup ctl:v8.5.0 pd -u http://<IP PD>:2379 store
```

`instance-id` và IP lấy từ `terraform output -json lab_config` hoặc `python3 scripts/lab.py status`.

## Truy cập SQL qua SSM tunnel

Cần AWS CLI v2 và [Session Manager plugin](https://docs.aws.amazon.com/systems-manager/latest/userguide/session-manager-working-with-install-plugin.html). Cổng 4000 không mở ra Internet.

```bash
python3 scripts/lab.py tunnel            # in lệnh
python3 scripts/lab.py tunnel --exec     # mở tunnel ngay (Ctrl+C để đóng)
python3 scripts/lab.py tunnel --exec --local-port 14000   # khi cổng 4000 trên laptop đã bận
```

Ở terminal khác:

```bash
mysql --comments -h 127.0.0.1 -P 4000 -u root -p
```

Nếu cổng 4000 trên máy đang có TiDB khác (ví dụ Docker), lệnh trên vào nhầm server đó. Dùng `--local-port 14000` cùng `-P 14000`, và chạy `SELECT VERSION();` để đối chiếu với `tidb_version` trước khi thay đổi dữ liệu.

### Mật khẩu root

`deploy` sinh mật khẩu ngẫu nhiên và lưu dạng `SecureString` tại `/tidb-lab/<name>/root-password` trong SSM Parameter Store. Node chỉ nhận hash; mật khẩu không nằm trong Terraform state hay lịch sử Run Command.

Lấy lại mật khẩu:

```bash
python3 scripts/lab.py root-password            # in ra màn hình
python3 scripts/lab.py root-password | pbcopy   # macOS: chép vào clipboard, không hiện
```

Hoặc dùng AWS CLI:

```bash
aws ssm get-parameter --name /tidb-lab/<name>/root-password --with-decryption --query Parameter.Value --output text --region <region>
```

Cluster đã có mật khẩu do bạn tự đặt: lưu mật khẩu đang dùng vào SSM. Lệnh hỏi mật khẩu ở dạng ẩn, không đổi gì trong TiDB và không kiểm tra được mật khẩu đúng hay sai.

```bash
python3 scripts/lab.py root-password --import
```

Đổi mật khẩu: đăng nhập qua tunnel, chạy câu SQL dưới đây, rồi cập nhật SSM bằng `python3 scripts/lab.py root-password --import --overwrite`. Nếu bỏ qua bước sau, SSM vẫn giữ mật khẩu cũ.

```sql
ALTER USER 'root'@'%' IDENTIFIED BY '<mật khẩu mới>';
```

Ai có quyền `ssm:GetParameter` trên tham số này đều đọc được mật khẩu, kể cả người có quyền root trên node, vì `AmazonSSMManagedInstanceCore` cho phép node đọc tham số SSM.

## Bật monitoring và Top SQL

Prometheus cấp metrics cho **Overview** và **Monitoring**. NgMonitoring phục vụ **Top SQL**. Grafana cung cấp các dashboard chi tiết. Cả ba chạy trên `tidb-1`, dùng ổ `/tidb-data` hiện có. Prometheus giữ metrics 7 ngày. Terraform chỉ mở cổng `9090` và `12020` giữa các node trong security group của lab. [TiUP topology](https://docs.pingcap.com/tidb/stable/tiup-cluster-topology-reference/)

1. Đặt `enable_monitoring = true` trong `terraform/lab.auto.tfvars`, rồi lập kế hoạch và áp dụng. Với cluster đã deploy và cấu hình EC2 hiện tại, phần monitoring chỉ thêm hai rule nội bộ và cập nhật SSM Automation cùng các output. Xem kỹ kế hoạch trước khi apply nếu Terraform báo thay đổi EC2.

   ```bash
   terraform -chdir=terraform plan -out=lab.tfplan
   terraform -chdir=terraform apply lab.tfplan
   ```

2. Khi phiên lab đang chạy, chạy `python3 scripts/lab.py deploy` từ máy local. Trên cluster mới, lệnh cài monitoring cùng TiDB. Trên cluster đã deploy, lệnh cập nhật script bật/tắt và giữ nguyên topology đang chạy. Bước 3 đưa monitoring vào cụm hiện có.

3. **Chỉ cho cluster đã deploy trước khi bật monitoring.** In cấu hình scale-out và lấy instance ID của `tidb-1` bằng `terraform -chdir=terraform output -json nodes`. Mở SSM shell tới node đó, chuyển sang `ubuntu` và lưu nguyên nội dung YAML vừa in vào `~/monitoring.yaml`.

   ```bash
   # Máy local
   terraform -chdir=terraform output -raw monitoring_scale_out_yaml
   aws ssm start-session --target <INSTANCE_ID_TIDB_1> --region ap-northeast-1
   ```

   ```bash
   # Trong SSM shell trên tidb-1
   sudo -iu ubuntu
   ~/.tiup/bin/tiup cluster display tidb-lab
   nano ~/monitoring.yaml
   ~/.tiup/bin/tiup cluster scale-out tidb-lab ~/monitoring.yaml \
     --user ubuntu -i ~/.ssh/tidb_lab_ed25519
   ~/.tiup/bin/tiup cluster display tidb-lab
   curl -fsS http://127.0.0.1:9090/-/ready
   ```

   Bỏ qua lệnh `scale-out` nếu `display` đã liệt kê cả `prometheus` và `grafana`. Nếu chỉ có một trong hai, giữ trong YAML phần ứng với dịch vụ còn thiếu. Chờ hai dịch vụ báo `Up`. [TiUP scale-out](https://docs.pingcap.com/tidb/stable/scale-tidb-using-tiup/)

4. Chạy `python3 scripts/lab.py tunnel-dashboard --exec` ở terminal local rồi mở [TiDB Dashboard](http://127.0.0.1:2379/dashboard/). Nếu `check` đánh dấu node PD khác là `UI`, truyền `--pd-node` với tên node đó, ví dụ `--pd-node pd-2`. Vào **Top SQL → Settings → Enable Feature → Save**, chạy vài truy vấn qua tunnel SQL rồi chờ khoảng một phút. [Top SQL](https://docs.pingcap.com/tidb/stable/top-sql/#enable-top-sql)

5. Để mở Grafana, chạy lệnh sau ở terminal local và vào [Grafana](http://127.0.0.1:3000/).

   ```bash
   python3 scripts/lab.py tunnel-grafana --exec
   ```

   Giữ mỗi tunnel trong một terminal riêng. Bỏ `--exec` để in lệnh AWS, hoặc dùng `--local-port` nếu cổng mặc định đang bận. Nếu quyền operator cũ chỉ cho phép tunnel tới `tidb-1`, cập nhật policy của operator từ output Terraform `operator_policy_json` để mở tunnel tới PD.

## Kiểm tra ghi một dòng, dừng cụm, đọc lại

Đây là phép kiểm chứng thực tế trên AWS (chưa chạy trong bước tạo mã). Có thể dùng phiên rút ngắn theo hướng dẫn lifecycle.

1. Mở tunnel và ghi dữ liệu:

   ```sql
   CREATE DATABASE IF NOT EXISTS labcheck;
   CREATE TABLE IF NOT EXISTS labcheck.t (id INT PRIMARY KEY, note VARCHAR(64), created_at DATETIME DEFAULT CURRENT_TIMESTAMP);
   INSERT INTO labcheck.t (id, note) VALUES (1, 'before-stop');
   SELECT * FROM labcheck.t;
   ```

2. Dừng cả cụm: `python3 scripts/lab.py stop` (hoặc chờ lịch tự tắt). Chờ `python3 scripts/lab.py status` báo mọi EC2 `stopped`.
3. Bật lại: `python3 scripts/lab.py start`, rồi `python3 scripts/lab.py check`.
4. Mở tunnel lại và đọc:

   ```sql
   SELECT * FROM labcheck.t WHERE id = 1;   -- phải trả về dòng 'before-stop'
   ```

## Scale-out

Tạo EC2 và đưa vào cluster là hai bước tách biệt.

1. Tăng số node trong `lab.auto.tfvars`, ví dụ `roles.tikv.count = 3`, rồi `terraform apply`. Node mới có khóa ổn định `tikv-2`, `tikv-3`; node cũ không đổi. Topology trong output được render lại nhưng cluster chưa thay đổi.
2. Bật phiên (nếu chưa) để mọi node, kể cả node mới, đang chạy.
3. Đưa node vào cluster:

   ```bash
   python3 scripts/lab.py scale-out --nodes tikv-2,tikv-3
   ```

   Lệnh từ chối node không có trong `lab_config` (chưa apply) và node đã có trong `tiup cluster display`. Nó gửi khóa công khai tới node mới, tạo file scale-out chỉ chứa các node đó, chạy `tiup cluster check --cluster --apply` rồi `tiup cluster scale-out --yes`.

4. `python3 scripts/lab.py check` để thấy store mới ở trạng thái `Up`.

### Chuyển sang 3 TiKV và tăng số replica

Với 1 TiKV, PD dùng `max-replicas = 1`. Khi đã có 3 TiKV ở trạng thái `Up`:

1. Đặt `pd_max_replicas = 3` trong tfvars và `terraform apply` (Terraform từ chối nếu `pd_max_replicas` lớn hơn số TiKV). Bước này chỉ cập nhật topology trong output.
2. Áp dụng cho cluster đang chạy, trên `tidb-1` (`sudo -iu ubuntu`):

   ```bash
   ~/.tiup/bin/tiup ctl:v8.5.0 pd -u http://<IP PD>:2379 config set max-replicas 3
   ```

   hoặc qua SQL: ``SET CONFIG pd `replication.max-replicas` = 3;``

3. Giữ meta TiUP khớp để `reload` sau này không đặt lại giá trị cũ: `~/.tiup/bin/tiup cluster edit-config tidb-lab`, sửa `server_configs.pd."replication.max-replicas": 3`.
4. Chờ PD bổ sung bản sao, kiểm tra đến khi không còn region thiếu peer:

   ```bash
   ~/.tiup/bin/tiup ctl:v8.5.0 pd -u http://<IP PD>:2379 region check miss-peer   # "count": 0 là xong
   ~/.tiup/bin/tiup ctl:v8.5.0 pd -u http://<IP PD>:2379 config show replication
   ```

   Hoặc SQL: `SELECT COUNT(*) FROM information_schema.tikv_region_peers GROUP BY region_id HAVING COUNT(*) < 3;` không còn dòng nào.
5. `python3 scripts/lab.py check` phải báo `PD replication.max-replicas: 3 (topology: 3)`.

HA đầy đủ cần 3 PD + 3 TiKV + ít nhất 2 TiDB. Thêm PD dùng cùng `scale-out --nodes pd-2,pd-3`. Mọi node vẫn ở một AZ nên không chịu được lỗi AZ.

## Scale-in (trước khi xóa EC2)

Không có lệnh tự động xóa node hay dữ liệu. Giảm `count` trong Terraform sẽ xóa EC2 có **index lớn nhất** (ví dụ `tikv-3`), kèm ổ dữ liệu. Phải scale-in bằng TiUP trước, đúng các node đó.

1. Nếu số TiKV sau khi giảm nhỏ hơn `max-replicas`, hạ `max-replicas` trước (pd-ctl `config set max-replicas 1`, sửa `edit-config` và `pd_max_replicas`) và chờ PD xử lý xong.
2. Trên `tidb-1`:

   ```bash
   ~/.tiup/bin/tiup cluster scale-in tidb-lab --node <IP tikv-3>:20160
   ~/.tiup/bin/tiup cluster display tidb-lab     # chờ trạng thái Tombstone
   ~/.tiup/bin/tiup cluster prune tidb-lab
   ```

   TiKV/TiFlash chuyển sang `Pending Offline` và cần thời gian di chuyển region; đừng dừng phiên lab giữa chừng. PD, TiDB, TiProxy bị gỡ ngay.
3. Khi node đã biến mất khỏi `display`, giảm `count` trong tfvars và `terraform apply`.

Không giảm xuống dưới 1 PD, 1 TiKV, 1 TiDB; không scale-in `tidb-1` (node chứa TiUP).

## TiFlash và TiProxy

Mặc định tắt (`count = 0`), không có section `tiflash_servers`/`tiproxy_servers` trong topology. Có ví dụ tfvars trong `terraform/examples/`.

- **TiFlash**: đặt `roles.tiflash.count = 1` (r5.xlarge, 100 GiB), apply, rồi `scale-out --nodes tiflash-1`. Tạo bản sao cột cho bảng: `ALTER TABLE labcheck.t SET TIFLASH REPLICA 1;` và theo dõi `SELECT * FROM information_schema.tiflash_replica;` đến khi `AVAILABLE = 1`. Số TiFlash replica không vượt quá số node TiFlash.
- **TiProxy**: đặt `roles.tiproxy.count = 1`, apply, rồi `scale-out --nodes tiproxy-1`. Khi có TiProxy, topology đặt `graceful-wait-before-shutdown: 15` cho TiDB để TiProxy chuyển phiên trước khi TiDB dừng. Với cluster đã deploy, giá trị này cần `tiup cluster edit-config` + `tiup cluster reload tidb-lab -R tidb`. TiUP tự điền địa chỉ PD cho TiProxy; với TiDB v8.x và TiUP mới, TiUP tự tạo chứng chỉ ký session token. Kết nối SQL qua TiProxy ở cổng 6000: tunnel tới node TiProxy với `portNumber` 6000 (lệnh `tunnel` chỉ dựng sẵn cổng 4000 của `tidb-1`). Phiên bản TiProxy do TiUP chọn (mới nhất); muốn ghim thì thêm `component_versions` qua `edit-config`.

Nếu bật TiFlash/TiProxy ngay từ đầu (trước lần `deploy` đầu tiên), `deploy` đưa chúng vào luôn, không cần `scale-out`.

### Endpoint MySQL qua NLB và Let’s Encrypt

Đặt `tiproxy_nlb.hostname` trong `terraform/lab.auto.tfvars` và giữ `allowed_ipv4_cidrs = []` trong lần tạo đầu. Terraform tạo NLB IPv4, listener TCP `6000` và target group cho các node TiProxy. NLB dùng subnet hiện tại của lab. Rule từ NLB chỉ mở cổng SQL trên security group của TiProxy.

1. Chạy `terraform -chdir=terraform output -json tiproxy_endpoint`. Nếu đặt `tiproxy_nlb.cloudflare_zone_name`, `terraform apply` tự tạo CNAME **DNS only** từ `hostname` tới `nlb_dns_name`. Khi đó `plan`, `apply` và `destroy` cần biến môi trường `CLOUDFLARE_API_TOKEN` có quyền **Zone:Zone:Read** và **Zone:DNS:Edit** trên zone; không ghi token vào tfvars. Nếu để trống, tạo CNAME này thủ công. Khi cấp chứng chỉ Let’s Encrypt với `certbot certonly --manual --preferred-challenges dns -d <hostname>`, tạo TXT `_acme-challenge` với giá trị Certbot cung cấp và chờ bản ghi xuất hiện trước khi xác nhận trong Certbot. [Let’s Encrypt DNS-01](https://letsencrypt.org/docs/challenge-types/#dns-01-challenge)
2. Cài `fullchain.pem` và `privkey.pem` trên từng node TiProxy bằng kênh được bảo vệ, cấp quyền đọc riêng cho dịch vụ và cấu hình `security.server-tls.cert/key` trong TiUP. Giữ private key ngoài repo, Terraform state và log SSM. [TLS của TiProxy](https://docs.pingcap.com/tidb/stable/tiproxy-overview/#security)
3. Xác nhận phía TiDB yêu cầu TLS cho các kết nối SQL public và TiProxy chỉ dùng TLS với backend khi client cũng dùng TLS. Cấu hình `require-backend-tls = true` riêng lẻ chỉ yêu cầu TLS từ proxy đến TiDB. Nếu dùng `require_secure_transport` trên TiDB, kiểm tra trước rằng các kết nối trực tiếp và kết nối quản trị đang dùng TLS, vì biến này áp dụng cho cả cluster. Kiểm tra tài khoản SQL được phép sử dụng endpoint đã đặt mật khẩu. [TiDB yêu cầu TLS](https://docs.pingcap.com/tidb/stable/enable-tls-between-clients-and-servers/)
4. Cho phép một CIDR thử nghiệm trước. Kiểm tra target healthy và `mysql --host <hostname> --port 6000 --ssl-mode=VERIFY_IDENTITY --ssl-ca=<CA-bundle> --user <user> -p` chạy được `SELECT 1`. Dùng lại tài khoản đó với `--ssl-mode=DISABLED` để xác nhận đăng nhập không mã hóa bị từ chối. Sau khi đạt hai kiểm tra, đặt `allowed_ipv4_cidrs = ["0.0.0.0/0"]` nếu muốn mở public, hoặc đặt các CIDR được phép.
5. Trước khi chứng chỉ hết hạn, chạy lại DNS-01 hoặc dùng hook DNS được cấp quyền để tự động gia hạn. Cài PEM mới lên TiProxy và xác minh chứng chỉ mới đang được phục vụ. NLB vẫn tồn tại khi lab dừng EC2 và được tính phí theo giờ. [Gia hạn Certbot](https://eff-certbot.readthedocs.io/en/stable/using.html#renewing-certificates) · [Giá NLB](https://aws.amazon.com/elasticloadbalancing/pricing/)

#### Giữ cert và key qua TiUP reload hoặc restart

Nếu TiUP sinh TOML thiếu `security.server-tls.cert` và `key`, có thể thêm systemd drop-in riêng trên `tiproxy-1`. Hook dùng các PEM đã cài, bổ sung đúng hai đường dẫn vào TOML ngay trước khi TiProxy khởi động và giữ các thiết lập SQL/PD khác trong file. Cấu hình qua API TiProxy chỉ dùng để thử chứng chỉ đang chạy. [systemd ExecStartPre](https://www.freedesktop.org/software/systemd/man/latest/systemd.service.html#ExecStartPre=) · [API TiProxy](https://docs.pingcap.com/tidb/stable/tiproxy-api/#set-tiproxy-configuration)

1. Chép [tiproxy-apply-tls.py](../scripts/remote/tiproxy-apply-tls.py) lên `tiproxy-1`, rồi cài script với quyền root. `run_tiproxy.sh` cho biết đường dẫn TOML thực tế. Hook chạy bằng user của service, nên user đó cần đọc được PEM và ghi được vào thư mục `conf`.

   ```bash
   sudo install -D -o root -g root -m 0755 tiproxy-apply-tls.py /usr/local/libexec/tiproxy-apply-tls.py
   grep -n -- --config /tidb-data/deploy/tiproxy-6000/scripts/run_tiproxy.sh
   systemctl show tiproxy-6000 -p User
   ```

2. Tạo drop-in. Thay đường dẫn TOML trong `ExecStartPre` nếu script khởi động chỉ tới file khác.

   ```bash
   sudo install -d -m 0755 /etc/systemd/system/tiproxy-6000.service.d
   sudo tee /etc/systemd/system/tiproxy-6000.service.d/20-sql-tls.conf >/dev/null <<'EOF'
   [Service]
   ExecStartPre=/usr/bin/python3 /usr/local/libexec/tiproxy-apply-tls.py /tidb-data/deploy/tiproxy-6000/conf/tiproxy.toml /tidb-data/tiproxy-tls/fullchain.pem /tidb-data/tiproxy-tls/privkey.pem
   EOF
   sudo systemctl daemon-reload
   sudo systemctl restart tiproxy-6000
   sudo systemctl is-active tiproxy-6000
   ```

3. Trên `tidb-1`, chạy `~/.tiup/bin/tiup cluster reload tidb-lab -R tiproxy`. Sau reload, kiểm tra lại qua SSM bằng `openssl s_client -starttls mysql` với `-verify_hostname` và `-verify_return_error`. Reload thông thường khởi động lại TiProxy và chạy hook. Với `--skip-restart`, hook không chạy, nên dùng reload thông thường cho TiProxy có drop-in này. [TiUP reload TiProxy](https://docs.pingcap.com/tidb/stable/tiproxy-overview/#modify-tiproxy-configuration)

   Nếu cần gỡ hook, xóa riêng drop-in `20-sql-tls.conf`, chạy `sudo systemctl daemon-reload`, rồi dùng TiUP reload để sinh lại TOML. Giữ NLB đóng với Internet trong lúc kiểm tra.

## Sự cố thường gặp

| Hiện tượng | Xử lý |
|---|---|
| `deploy`/`check` exit 3 "instances are not running" | `python3 scripts/lab.py start`, chờ `status` báo SSM online |
| Lỗi ở bước cài TiUP | Node cần ra Internet (public IP + Internet Gateway) tới `tiup-mirrors.pingcap.com` |
| `tiup cluster deploy` lỗi SSH | Kiểm tra security group cho phép TCP 22 giữa các node; chạy lại `deploy` để gửi lại khóa công khai |
| `check` báo `max-replicas` khác topology | Làm theo phần "Chuyển sang 3 TiKV và tăng số replica" |
| `tidb-lab-services stop` exit khác 0 | Xem log trong `/home/ubuntu/tidb-lab/logs/`; EC2 vẫn bị dừng, dữ liệu trên EBS được giữ |
| Cần xem log TiUP chi tiết | `~/.tiup/logs/` và `/home/ubuntu/tidb-lab/logs/` trên `tidb-1` |

## Kiểm tra cục bộ (không gọi AWS)

```bash
cd tidb
python3 -m unittest discover -s tests -t .
shellcheck scripts/remote/*.sh
cd terraform && terraform fmt -check -recursive && terraform init -backend=false && terraform validate && terraform test
```

Các bước trên chỉ kiểm tra mã và topology. Deploy thật, scale-out và phép thử ghi/đọc qua stop/start là kiểm chứng trên AWS, cần làm riêng.
