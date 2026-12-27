# 03. Network design

Giả định: region `ap-northeast-1`, TiDB Cloud Dedicated trên AWS, kết nối private, multi-AZ.

## 1. Sơ đồ

```mermaid
flowchart TB
  subgraph AWS["AWS account (ap-northeast-1)"]
    subgraph VPC["VPC 10.40.0.0/16 (DNS hostnames + resolution ON)"]
      subgraph AZa["AZ 1a — private 10.40.0.0/22"]
        ENIa[Glue ENIs]
        VEa[VPCE ENI: secretsmanager, logs]
        TEa[VPCE ENI: TiDB PrivateLink]
      end
      subgraph AZc["AZ 1c — private 10.40.4.0/22"]
        ENIc[Glue ENIs]
        VEc[VPCE ENI]
        TEc[VPCE ENI: TiDB]
      end
      RT[Private route table<br/>local + S3 prefix list → gw endpoint<br/>no 0.0.0.0/0]
      S3GW[S3 Gateway endpoint]
    end
    S3[(S3)]
    SM[Secrets Manager]
    CWL[CloudWatch Logs]
  end
  subgraph TiDBCloud["TiDB Cloud Dedicated (PingCAP AWS account)"]
    NLB[Endpoint service / NLB] --> TIDB[(TiDB :4000)]
  end
  ENIa & ENIc -->|443| S3GW --> S3
  ENIa & ENIc -->|443| VEa & VEc
  VEa & VEc --> SM & CWL
  ENIa & ENIc -->|4000 TLS| TEa & TEc --> NLB
```

Bản editable: `docs/diagrams/network.drawio`.

## 2. Thành phần

| Thành phần | Thiết kế | Ghi chú |
|---|---|---|
| VPC | Dùng VPC có sẵn (`create_vpc=false`) hoặc tạo mới `/16` | Phải bật DNS hostnames và DNS resolution (điều kiện của interface endpoint private DNS và TiDB PrivateLink) |
| Private subnet | Ít nhất 2 AZ, mỗi subnet `/22` | Glue tạo **1 ENI cho mỗi DPU/worker**. Prd 10 worker × vài job song song: một subnet `/22` (~1.000 IP) là dư. |
| Route table | Chỉ có route `local` và S3 prefix list | Không có default route, nên không ra được internet |
| Security group `glue` | Inbound: **self-referencing all TCP** (Glue bắt buộc). Outbound: self all TCP, 443 tới S3 prefix list, 443 tới SG endpoint, 4000 tới SG TiDB endpoint (hoặc CIDR self-hosted) | Egress bị giới hạn |
| SG `vpce` | Inbound 443 từ SG `glue` | |
| SG `tidb-vpce` | Inbound 4000 từ SG `glue` | |
| S3 Gateway endpoint | Gắn vào route table private | Miễn phí, Glue cần nó để đọc script và dữ liệu |
| Interface endpoint | `secretsmanager`, `logs` (mặc định) | Mỗi endpoint × AZ đều tính tiền theo giờ (xem 07) |
| TiDB PrivateLink | `aws_vpc_endpoint` Interface tới endpoint service của TiDB Cloud | Bật private DNS **sau khi** TiDB Cloud accept (`tidb_private_dns_enabled`) |
| NAT Gateway | **Không tạo** (có biến `enable_nat_gateway`) | Chỉ dùng khi job bắt buộc phải gọi internet |
| Glue Connection | Loại `NETWORK`, mỗi subnet/AZ một connection, gắn tất cả vào job | Không chứa credential |

## 3. Luồng kết nối và TLS

1. Glue khởi tạo ENI trong subnet của connection và gắn SG `glue`.
2. Script, wheel và config được tải qua S3 Gateway endpoint.
3. `GetSecretValue` đi qua interface endpoint (private DNS `secretsmanager.ap-northeast-1.amazonaws.com`).
4. Kết nối TiDB dùng host là private DNS của cluster, port 4000, TLS 1.2/1.3:
   - PyMySQL được gọi với `ssl_verify_cert=True, ssl_verify_identity=True` (kiểm tra CA **và** hostname).
   - CA của TiDB Cloud Dedicated tải từ console và lưu ở `s3://<etl>/certs/tidb-ca.pem` (tham số `tidb_ca_s3_uri`). Nếu để trống thì dùng trust store của runtime.
   - TiDB Cloud không ép client phải dùng TLS. Vì vậy phía client luôn bật TLS, và DB user được tạo với `REQUIRE SSL` (`sql/grants/001_roles.sql`).
5. Log của Spark job đi qua interface endpoint `logs`.

Thông tin TiDB Cloud (docs ngày 2026-12-17):

- Customer tạo interface endpoint tới endpoint service, tạo private endpoint connection trên console, rồi `modify-vpc-endpoint --private-dns-enabled`.
- Mặc định endpoint phải cùng region; cross-region phải yêu cầu riêng.
- Port mặc định là 4000.
- Hỗ trợ TLS 1.2/1.3, không hỗ trợ mutual TLS.

## 4. Phương án TiDB self-hosted

| Tình huống | Thiết kế |
|---|---|
| TiDB trên EC2/EKS trong cùng VPC | `tidb_cidr_blocks = [<cidr subnet TiDB>]` để mở egress 4000. Trên SG của TiDB (do bên TiDB quản lý) mở inbound 4000 từ SG `glue`. |
| TiDB ở VPC khác, cùng region (lab `infra-aws/tidb`) | VPC peering do stack [`data-platform-network`](../../data-platform-network/README.md) quản lý (link `glue-tidb`): peering, route hai chiều, egress trên SG `glue`, inbound trên SG TiDB và private DNS. Stack glue **không** cần `tidb_cidr_blocks` |
| TiDB ở VPC khác, nối bằng Transit Gateway | Route tới CIDR TiDB và `tidb_cidr_blocks` |
| TiDB khác region | Inter-region peering/TGW: có thêm phí truyền dữ liệu inter-region và độ trễ. Chỉ nên dùng cho thử nghiệm. **Khuyến nghị**: dựng TiDB DEV trong cùng region. |
| TLS self-hosted | Bật `security.ssl-*` trên TiDB, phát hành cert có SAN đúng hostname, đưa CA lên `certs/`. Riêng dev với TiDB lab chưa có cert: `tidb_tls = false` (chỉ dữ liệu test) |
| Lưu ý | Không dùng NLB public / IP public cho DB |

## 5. DNS

- Interface endpoint của AWS service dùng private DNS, nên SDK gọi đúng hostname mặc định.
- TiDB PrivateLink: dùng hostname do TiDB Cloud cấp. Hostname này khớp với SAN của certificate, nên `ssl_verify_identity` thành công. Không dùng DNS của VPCE (`vpce-...`) vì sẽ sai hostname.
- Self-hosted: tạo Route 53 private hosted zone (ví dụ `tidb.internal`) trỏ tới NLB/IP nội bộ, và cert cấp cho tên đó.

## 6. Checklist khi lên DEV

1. `aws ec2 describe-vpc-attribute` cho DNS support/hostnames trả về `true`.
2. Subnet còn đủ IP trống (≥ tổng số worker của các job chạy song song + 5).
3. Glue connection test (console: "Test connection") đi qua.
4. Chạy thử Python Shell job với file mẫu. Nếu timeout ở bước gọi AWS API → thiếu endpoint. Nếu timeout ở bước TiDB → kiểm tra SG/PrivateLink/DNS.
5. Kiểm tra `SELECT * FROM information_schema.CLUSTER_INFO`/`status` qua TLS bằng tài khoản ETL.
