# Terraform TiDB lab trên AWS

Nguồn: [Page kế hoạch](https://chatgpt.com/space/page_610c543b22e4819198883e555723c5e6) · Bản xuất ngày 2026-12-04 (Asia/Tokyo).

Sơ đồ hạ tầng đi kèm: [infra.md](infra.md).

---

Tạo Terraform trong một folder mới để triển khai TiDB lab trên AWS, dễ tùy chỉnh thêm thành phần theo hướng production và tự tắt EC2 để tiết kiệm chi phí.

# Phạm vi

- Topology khởi đầu đã chọn: 3 EC2 riêng, gồm 1 PD + 1 TiKV + 1 TiDB. Cụm không có HA; TiKV dùng một bản sao với PD replication.max-replicas=1. Cần chọn lại loại máy và dung lượng EBS; chi phí một máy trước đây không còn áp dụng.

- Terraform cấu hình riêng số lượng node, loại máy và ổ đĩa theo vai trò; hỗ trợ thêm TiFlash, TiProxy và các thành phần khác về sau. Phân biệt tạo EC2 với thao tác đưa thành phần vào cluster.

- Bắt đầu phiên test bằng một lệnh bật cả cụm đã được người dùng chọn. Tự dừng sau 4 giờ tính từ lúc bắt đầu phiên, gồm cả thời gian khởi động; không tự bật theo lịch. Giới hạn theo phiên, không phải tổng 4 giờ/ngày. Lệnh start lặp lại khi phiên đang chạy không tự kéo dài hạn tắt.

- Có script tắt toàn bộ cụm thủ công theo yêu cầu người dùng, độc lập với việc vẫn giữ cơ chế tự tắt sau 4 giờ. Script gọi cùng quy trình dừng có timeout/fallback, chờ mọi EC2 stopped, giữ nguyên EBS và chạy lặp lại an toàn.

- VPC riêng cho lab đã được chọn. Đề xuất triển khai public subnet, các node giao tiếp qua private IP; SSM phục vụ quản trị, không mở database ra Internet và không dựng NAT Gateway.

- Region đề xuất mặc định ap-southeast-2, có thể đổi qua biến Terraform. Mặc định đề xuất đặt các node trong cùng một AZ để tiết kiệm chi phí lab.

# Thiết kế đề xuất để duyệt

**Phiên chạy 4 giờ.** Cung cấp các lệnh start, stop và status. Start đặt lịch tắt bên AWS trước khi bật EC2; không bật máy nếu đặt lịch thất bại. Chờ EC2/SSM sẵn sàng rồi khởi động PD → TiKV → TiDB. Nếu start lỗi giữa chừng, hạn tắt vẫn còn hiệu lực. TiUP dùng topology dựa trên private IP.

**Dừng và giữ dữ liệu.** EventBridge Scheduler gọi SSM Automation khi hết phiên: thử dừng TiDB → TiKV → PD với timeout hữu hạn, sau đó StopInstances cho toàn bộ node kể cả khi bước dừng dịch vụ thất bại. Dùng EBS gp3 mã hóa, dữ liệu nằm trên volume riêng và giữ qua stop/start. Lịch tự tắt được giữ cho đến khi xác nhận mọi EC2 đã stopped; khi dừng sớm thành công mới hủy lịch phiên. Định danh phiên và khóa chống thao tác đồng thời ngăn lịch cũ tác động phiên mới. Khi cần giữ dữ liệu qua destroy phải có hướng dẫn snapshot/backup riêng.

# Cấu hình lab đề xuất

| Vai trò | Số EC2 | Loại máy | Root gp3 | Data gp3 |
|---|---:|---|---:|---:|
| PD | 1 | t3.medium | 20 GiB | 20 GiB |
| TiKV | 1 | t3.xlarge | 20 GiB | 100 GiB |
| TiDB | 1 | t3.large | 20 GiB | 20 GiB |

Đây là cấu hình test chức năng do người lập kế hoạch đề xuất, thấp hơn khuyến nghị phát triển/test chính thức của PingCAP. Không dùng làm benchmark production. Chọn Ubuntu 22.04 LTS x86_64 và ghim phiên bản TiDB LTS tương thích khi triển khai. Có thể thay instance type, disk và resource limit theo vai trò.

# Mạng và quản trị đề xuất

VPC riêng có public subnet trong một AZ, Internet Gateway và public IPv4 tự cấp cho các node. Các dịch vụ cluster giao tiếp bằng private IP; database không mở ra Internet. Laptop dùng SSM port forwarding. TiUP đặt trên node TiDB để không cần thêm máy quản trị; SSH nếu cần cho TiUP chỉ cho phép giữa các node qua private network. Không đưa private key vào Terraform state hoặc user data.

# Mở rộng

Terraform quản lý node theo vai trò và định danh ổn định. Có biến cấu hình và ví dụ thêm PD, TiKV, TiDB, TiFlash và TiProxy, mặc định TiFlash/TiProxy tắt. Sinh topology TiUP và cung cấp quy trình deploy, scale-out, kiểm tra cluster; tạo EC2 mới không tự được xem là đã tham gia cluster. Khi chuyển sang 3 TiKV, phải cập nhật số replica và kiểm tra replication hoàn tất. Giảm node cần scale-in theo TiUP trước khi xóa EC2; không làm tự động việc xóa dữ liệu.

# Các bước thực hiện sau khi được duyệt

1. Tạo folder tidb/ độc lập trong repository; giữ quy ước Terraform/provider hiện có, có allowed_account_ids, biến đầu vào, outputs và ví dụ tfvars.

2. Viết Terraform cho VPC, Security Groups, EC2 theo vai trò, EBS, IAM/SSM và tài nguyên phục vụ lịch dừng phiên.

3. Viết bootstrap, cấu hình TiUP và lệnh deploy/start/stop/status/scale-out; có timeout, thông báo lỗi và hướng dẫn truy cập bằng SSM.

4. Thêm README tiếng Việt về cài đặt, vận hành, mở rộng, chi phí và giữ dữ liệu. Tính lại chi phí theo cấu hình ba máy và dịch vụ điều phối.

5. Chạy terraform fmt, init với backend tắt và validate; kiểm tra script, render topology và mô phỏng lỗi start/stop. Chỉ chạy plan với tài khoản AWS nếu có quyền và thông tin phù hợp. Bàn giao mã, không terraform apply trong phạm vi tạo mã này.

# Tiêu chí hoàn thành

- Terraform validate thành công; mặc định tạo đúng ba vai trò và VPC riêng, không mở SQL ra Internet.

- Lệnh start không chạy EC2 nếu chưa có lịch tắt; gọi lặp lại không gia hạn ngoài ý muốn; lỗi giữa chừng vẫn có lịch dừng.

- Có timeout/fallback dừng EC2 nếu dừng dịch vụ thất bại, IAM giới hạn vào tài nguyên của cluster.

- Script stop thủ công dừng mọi node và giữ dữ liệu; gọi lại khi đã stopped không gây lỗi ngoài ý muốn. Nếu stop chưa hoàn tất, lịch tự tắt 4 giờ còn hiệu lực. Kiểm tra tình huống stop thủ công trùng lúc lịch tự tắt chạy.

- Có hướng dẫn kiểm tra trên AWS bằng phiên rút ngắn: ghi một dòng dữ liệu, chờ cả cụm stopped, bật lại và đọc được dòng đó.

- Có cấu hình minh họa TiFlash/TiProxy và scale-out; phân biệt kiểm tra cục bộ với kiểm chứng thực tế trên AWS chưa chạy.

# Chờ duyệt

Các lựa chọn người dùng đã chốt: cụm 1 PD + 1 TiKV + 1 TiDB trên ba EC2, VPC riêng, một lệnh bật cụm, script tắt thủ công cả cụm và vẫn tự tắt sau phiên 4 giờ. Các mặc định về region, kích thước máy, dung lượng ổ đĩa và thiết kế điều phối ở trên là đề xuất để duyệt cùng toàn bộ kế hoạch. Không còn câu hỏi yêu cầu phỏng vấn riêng nếu các mặc định này được chấp nhận.

# Tài liệu tham khảo

- [TiUP topology và các thành phần tùy chọn](https://docs.pingcap.com/tidb/stable/tiup-cluster-topology-reference/)

- [Yêu cầu phần cứng chính thức](https://docs.pingcap.com/tidb/stable/hardware-and-software-requirements/)

- [EventBridge Scheduler universal targets](https://docs.aws.amazon.com/scheduler/latest/UserGuide/managing-targets-universal.html)

- [SSM Automation gọi AWS API](https://docs.aws.amazon.com/systems-manager/latest/userguide/automation-action-executeAwsApi.html)

