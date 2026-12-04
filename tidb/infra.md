# Hạ tầng TiDB lab trên AWS

Sơ đồ thiết kế cho cụm gồm **3 EC2 riêng: 1 PD + 1 TiKV + 1 TiDB**, trong VPC riêng. Region mặc định đề xuất là Sydney (`ap-southeast-2`), có thể tùy chỉnh khi triển khai Terraform. Tài liệu này mô tả thiết kế; chưa xác nhận tài nguyên đã được triển khai trên AWS.

## Sơ đồ hạ tầng

```mermaid
flowchart TB
    USER["Máy của bạn<br/>Script start / stop / status<br/>MySQL client"]

    subgraph AWS["AWS — Sydney · ap-southeast-2"]
        SSM["Systems Manager<br/>Quản trị và port forwarding"]
        TIMER["EventBridge Scheduler<br/>Lịch tự tắt sau 4 giờ"]
        AUTO["SSM Automation<br/>Điều phối dừng cụm"]
        EC2API["EC2 API<br/>StartInstances / StopInstances"]

        subgraph VPC["VPC riêng cho TiDB lab"]
            IGW["Internet Gateway"]

            subgraph AZ["Public subnet — một Availability Zone"]
                DB["EC2: TiDB + TiUP<br/>t3.large · 2 vCPU / 8 GiB<br/>SQL port 4000"]
                KV["EC2: TiKV<br/>t3.xlarge · 4 vCPU / 16 GiB"]
                PD["EC2: PD<br/>t3.medium · 2 vCPU / 4 GiB"]

                DBDISK[("EBS gp3 mã hóa<br/>Root 20 + Data 20 GiB")]
                KVDISK[("EBS gp3 mã hóa<br/>Root 20 + Data 100 GiB")]
                PDDISK[("EBS gp3 mã hóa<br/>Root 20 + Data 20 GiB")]

                FLASH["Tùy chọn sau này<br/>EC2: TiFlash"]
                PROXY["Tùy chọn sau này<br/>EC2: TiProxy"]

                DB -->|"Đọc / ghi qua private IP"| KV
                DB -->|"Metadata / timestamp"| PD
                KV <-->|"Điều phối dữ liệu"| PD

                DB --- DBDISK
                KV --- KVDISK
                PD --- PDDISK

                PROXY -.->|"SQL"| DB
                KV -.->|"Đồng bộ dữ liệu"| FLASH
                DB -.->|"Truy vấn phân tích"| FLASH
            end

            IGW --- DB
            IGW --- KV
            IGW --- PD
        end

        SSM -->|"Tunnel SQL / lệnh quản trị"| DB
        SSM -->|"Lệnh quản trị"| KV
        SSM -->|"Lệnh quản trị"| PD
        TIMER --> AUTO
        AUTO -->|"1. Dừng dịch vụ qua TiUP"| DB
        AUTO -->|"2. Dừng toàn bộ EC2"| EC2API
        EC2API --> DB
        EC2API --> KV
        EC2API --> PD
    end

    USER -->|"Kết nối SQL qua SSM tunnel"| SSM
    USER -->|"Start: đặt hạn tắt trước khi bật cụm"| TIMER
    USER -->|"Start: bật các EC2 sau khi đặt lịch thành công"| EC2API
    USER -->|"Stop thủ công"| AUTO
```

Các đường nối Internet Gateway thể hiện đường ra Internet, không có nghĩa cho phép truy cập vào database từ Internet. Các mũi tên EC2 API thể hiện thao tác điều khiển tài nguyên. TiFlash và TiProxy là thành phần tùy chọn, chưa bật trong cấu hình lab ban đầu.

## Cấu hình khởi đầu đề xuất

| Vai trò | Số EC2 | Loại máy | Root gp3 | Data gp3 |
|---|---:|---|---:|---:|
| PD | 1 | t3.medium — 2 vCPU / 4 GiB | 20 GiB | 20 GiB |
| TiKV | 1 | t3.xlarge — 4 vCPU / 16 GiB | 20 GiB | 100 GiB |
| TiDB + TiUP | 1 | t3.large — 2 vCPU / 8 GiB | 20 GiB | 20 GiB |

Đây là cấu hình lab để test chức năng, thấp hơn khuyến nghị phát triển/test chính thức của PingCAP. Loại máy, số node và dung lượng ổ đĩa cần cấu hình được theo vai trò. Hệ điều hành đề xuất là Ubuntu Server 22.04 LTS x86_64, ghim phiên bản TiDB LTS khi triển khai.

## Mạng và truy cập

- Tạo VPC riêng, public subnet và Internet Gateway; ban đầu đặt ba node trong cùng một AZ.
- Mỗi node dùng public IPv4 tự cấp để tải phần mềm và kết nối SSM; public IP có thể đổi khi stop/start.
- Các dịch vụ cluster giao tiếp bằng private IP, không dùng public IP trong topology TiUP.
- Security Groups không mở SQL hoặc các cổng quản trị ra Internet. Chỉ cho phép các cổng cần thiết giữa các node.
- Máy cá nhân truy cập SQL qua SSM port forwarding đến TiDB port 4000.
- TiUP đặt trên node TiDB; SSH phục vụ TiUP, nếu cần, chỉ cho phép qua private network giữa các node. Không đặt private key trong Terraform state hoặc user data.
- Dùng EC2 instance profile cho SSM và IAM giới hạn quyền vào tài nguyên của cụm.
- Mô hình ban đầu chưa cần NAT Gateway, bastion hoặc load balancer.

## Bật, tắt và phiên sử dụng 4 giờ

| Thao tác | Luồng xử lý |
|---|---|
| Start thủ công | Đặt lịch tắt bên AWS → bật toàn bộ EC2 → chờ EC2/SSM sẵn sàng → khởi động PD → TiKV → TiDB |
| Hết 4 giờ | Scheduler gọi SSM Automation → thử dừng TiDB → TiKV → PD với timeout → StopInstances cho mọi EC2 |
| Stop thủ công | Chạy cùng quy trình dừng → chờ mọi EC2 stopped → hủy lịch của phiên |
| Status | Hiển thị trạng thái các node và hạn tự tắt của phiên |
| Bật lại | Tạo phiên mới, khởi động dịch vụ và dùng dữ liệu EBS của phiên trước |

Thời hạn 4 giờ tính từ lúc bắt đầu phiên, gồm cả thời gian khởi động. Đây là giới hạn theo phiên, không phải tổng thời gian sử dụng mỗi ngày. Lệnh start gọi lặp lại khi phiên đang chạy không tự gia hạn thời điểm tắt.

Không bật EC2 nếu chưa đặt lịch tắt thành công. Nếu khởi động lỗi giữa chừng, lịch tắt vẫn còn hiệu lực. Quy trình dừng phải có timeout và chuyển sang dừng EC2 kể cả khi không dừng được dịch vụ qua TiUP; cơ chế này vẫn phụ thuộc vào khả năng thực thi của các dịch vụ AWS và quyền IAM.

Script stop thủ công giữ lịch tự tắt cho đến khi xác nhận mọi máy đã stopped. Các thao tác cần định danh phiên, chống chạy đồng thời và xử lý trường hợp stop thủ công trùng lúc lịch tự tắt chạy. Lệnh stop gọi lại khi cụm đã dừng phải an toàn.

## Dữ liệu và khả năng mở rộng

EBS được mã hóa và giữ dữ liệu qua stop/start. Giữ dữ liệu qua việc xóa hoặc thay thế tài nguyên là yêu cầu khác; cần quy trình snapshot/backup và chính sách volume được ghi rõ khi triển khai.

Cụm ban đầu **không có HA**: một PD và một TiKV. Đặt PD `replication.max-replicas=1` cho lab và kiểm tra cấu hình replica thực tế.

Terraform cần hỗ trợ cấu hình node theo vai trò và định danh ổn định. Thêm TiFlash, TiProxy hoặc tăng PD/TiKV/TiDB cần cả tài nguyên EC2 lẫn thao tác deploy/scale-out bằng TiUP; tạo EC2 mới chưa đủ để node tham gia cluster.

Khi test HA, mở rộng lên 3 PD + 3 TiKV + ít nhất 2 TiDB, tăng số replica phù hợp và kiểm tra replication hoàn tất. Khả năng chịu lỗi AZ còn phụ thuộc cách bố trí node. Khi giảm node, scale-in bằng TiUP trước khi xóa EC2.

## Kiểm chứng khi triển khai

- Kiểm tra Terraform và cấu hình topology trước khi tạo tài nguyên.
- Dùng phiên test rút ngắn để xác nhận tự dừng toàn bộ EC2.
- Kiểm tra stop thủ công, gọi stop lặp lại và stop trùng lịch tự tắt.
- Kiểm tra timeout/fallback khi dừng dịch vụ thất bại.
- Ghi một dòng dữ liệu, dừng cụm, bật lại và xác nhận đọc được dòng đó.

## Tài liệu tham khảo

- [TiUP topology](https://docs.pingcap.com/tidb/stable/tiup-cluster-topology-reference/)
- [Yêu cầu phần cứng TiDB](https://docs.pingcap.com/tidb/stable/hardware-and-software-requirements/)
- [EventBridge Scheduler universal targets](https://docs.aws.amazon.com/scheduler/latest/UserGuide/managing-targets-universal.html)
- [SSM Automation gọi AWS API](https://docs.aws.amazon.com/systems-manager/latest/userguide/automation-action-executeAwsApi.html)
