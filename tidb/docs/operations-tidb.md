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

Exit code: 0 thành công, 1 lỗi, 2 sai tham số, 3 điều kiện chưa đạt (EC2 chưa chạy, cluster chưa deploy), 4 hết thời gian chờ.

## Cách triển khai hoạt động

- TiUP đặt trên node điều khiển `tidb-1`, chạy dưới user `ubuntu` (`/home/ubuntu/.tiup/bin/tiup`). Không cần máy quản trị riêng, laptop không SSH vào node nào; mọi lệnh đi qua SSM Run Command.
- TiUP cần SSH giữa các node qua private IP. Khóa `ed25519` được **tạo ngay trên `tidb-1`** tại `/home/ubuntu/.ssh/tidb_lab_ed25519`. Chỉ khóa công khai được gửi tới `authorized_keys` của user `ubuntu` trên từng node. Khóa riêng không rời node, không nằm trong Terraform, state, user data hay output.
- Topology dùng private IP, `deploy_dir = /tidb-data/deploy`, `data_dir = /tidb-data/data` (ổ dữ liệu gp3 mã hóa, giữ qua stop/start). TiUP tạo user hệ thống `tidb` trên mỗi node. Mặc định không deploy Prometheus/Grafana.
- Phiên bản TiDB ghim bằng biến Terraform `tidb_version` (mặc định `v8.5.0`). Đổi phiên bản trên cluster đã deploy là việc nâng cấp (`tiup cluster upgrade`), không làm bằng `deploy`.
- `deploy` cài `/usr/local/bin/tidb-lab-services` và `/etc/tidb-lab/services.env` trên `tidb-1`. Lifecycle gọi script này khi start/stop phiên:
  - `tidb-lab-services start` khởi động theo vai trò pd → tikv → tiflash → tidb → tiproxy, bỏ qua vai trò không có, dừng ở bước lỗi đầu tiên.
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
7. `tidb-lab-services start`.
8. `tiup cluster display` và so `replication.max-replicas` của PD với topology.

Chạy lại `deploy` an toàn: khóa, TiUP, file và cluster đã có đều được giữ. `deploy` không thêm node mới vào cluster đã tồn tại; dùng `scale-out`.

Sau deploy, user `root` của TiDB chưa có mật khẩu. Database chỉ truy cập được qua SSM tunnel, nhưng nên đặt mật khẩu ngay (xem phần SQL).

## Kiểm tra cluster

```bash
python3 scripts/lab.py check
```

In `tiup cluster display`, giá trị PD `max-replicas` và số store PD đang quản lý (TiFlash cũng là store). Exit code 3 nếu cluster chưa deploy, 1 nếu `max-replicas` khác topology.

Chạy lệnh TiUP thủ công trên `tidb-1`:

```bash
aws ssm start-session --target <instance-id của tidb-1> --region ap-southeast-2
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
mysql --comments -h 127.0.0.1 -P 4000 -u root
```

Đặt mật khẩu cho `root` lần đầu:

```sql
ALTER USER 'root'@'%' IDENTIFIED BY '<mật khẩu của bạn>';
```

Sau đó kết nối bằng `mysql ... -u root -p`.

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
