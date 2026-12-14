# Đọc TiDB Dashboard khi vận hành production

Hướng dẫn này dành cho TiDB Self-Managed 8.5.x triển khai bằng TiUP. Dùng **TiDB Dashboard** để xác định instance, câu SQL hoặc key range liên quan. Dùng **Grafana → TiDB → Performance Overview** để đối chiếu độ trễ theo từng thành phần, rồi mở dashboard riêng của TiDB, TiKV hoặc PD khi cần xem sâu hơn. Với lab trong repo, xem [cách bật monitoring và mở tunnel](operations-tidb.md#bật-monitoring-và-top-sql). [Performance Overview của PingCAP](https://docs.pingcap.com/tidb/stable/performance-tuning-methods/)

Xem tên dashboard, biểu đồ và thứ tự kiểm tra trong [hướng dẫn Grafana cho production](grafana-production.md).

## Kiểm tra trong 5 phút đầu

1. **Xác định ảnh hưởng từ phía ứng dụng.** Ghi giờ bắt đầu kèm múi giờ, endpoint hoặc nhóm khách hàng bị ảnh hưởng, p95/p99 và tỷ lệ lỗi. Chọn cùng khoảng thời gian trên Dashboard, Grafana và ứng dụng. So với một khoảng bình thường có lưu lượng tương đương. Đánh dấu thời điểm deploy, DDL, backup hoặc batch job nếu chúng trùng với sự cố.
2. **Mở Overview.** Đọc QPS thành công/thất bại cùng độ trễ. QPS tăng nhưng latency và error rate ổn định thường phản ánh tải tăng. QPS giảm cùng timeout có thể là ứng dụng bỏ cuộc, retry hoặc ngừng gửi request. Kiểm tra phía ứng dụng trước khi kết luận tải đã giảm. Ô trống hoặc `No data` cần kiểm tra Prometheus, scrape target và khoảng thời gian đang chọn. [Overview](https://docs.pingcap.com/tidb/stable/dashboard-overview/) · [Dashboard FAQ](https://docs.pingcap.com/tidb/stable/dashboard-faq/)
3. **Mở Cluster Info.** Kiểm tra `Instances`, `Hosts` và `Disks`. Tìm node `Down` hoặc `Unreachable`, uptime vừa reset và ổ đĩa sắp đầy. Đối chiếu phiên bản và lịch bảo trì nếu có node vừa restart. Nếu một TiKV đang `Leaving`, chờ quá trình chuyển dữ liệu hoàn tất và xác nhận trạng thái `Tombstone` bằng quy trình scale-in trước khi gỡ máy. [Cluster Info](https://docs.pingcap.com/tidb/stable/dashboard-cluster-info/)
4. **Khoanh vùng trong Performance Overview.** Xem `Database Time By SQL Phase`, `SQL Execute Time Overview` và phần phân rã latency. Database time là tổng thời gian xử lý SQL đồng thời trên TiDB, nên có thể tăng khi số request tăng dù từng request vẫn nhanh. Đọc nó cùng QPS, p95/p99 và mức sử dụng tài nguyên từng instance. [Performance tuning overview](https://docs.pingcap.com/tidb/stable/performance-tuning-overview/) · [Performance Overview](https://docs.pingcap.com/tidb/stable/performance-tuning-methods/)

**Đọc QPS và p99 cùng nhau.** QPS đếm câu SQL mỗi giây, còn TPS đếm giao dịch mỗi giây. p99 latency là ngưỡng mà khoảng 99% mẫu trong cửa sổ quan sát hoàn thành trong thời gian đó hoặc nhanh hơn. Khi p99 tăng còn latency trung bình gần như đứng yên, kiểm tra nhóm request chậm và biểu đồ theo instance. Xem cả số mẫu nếu lưu lượng thấp. [Các chỉ số hiệu năng của TiDB](https://docs.pingcap.com/tidb/stable/performance-tuning-overview/)

## Chọn trang theo câu hỏi

| Câu hỏi | Trang và cách đọc |
|---|---|
| Kiểu câu SQL nào chiếm nhiều thời gian nhất trong khoảng sự cố? | **SQL Statements.** Lọc thời gian và schema, nhóm theo SQL digest rồi sắp theo tổng latency. Đọc kèm số lần chạy và latency trung bình / tối đa. Một mẫu chạy rất nhiều có thể chiếm tổng latency lớn dù mỗi lần chạy nhanh. Xem các execution plan của cùng digest nếu vấn đề xuất hiện sau deploy hoặc thay đổi schema. [SQL Statements](https://docs.pingcap.com/tidb/stable/dashboard-statement-list/) |
| Câu SQL nào dùng nhiều CPU trên node đang nóng? | **Top SQL.** Chọn đúng TiDB hoặc TiKV instance và khung giờ. Đối chiếu CPU của node với câu SQL đứng đầu, sau đó mở cùng mẫu trong SQL Statements hoặc Slow Queries để xem plan. Top SQL cần NgMonitoring và chỉ có dữ liệu từ lúc bật tính năng. [Top SQL](https://docs.pingcap.com/tidb/stable/top-sql/) |
| Vì sao một lần chạy cụ thể chậm? | **Slow Queries.** Mở bản ghi đúng thời điểm để xem plan, các pha xử lý, số key đã quét, thời gian Coprocessor và thông tin transaction. Thời gian các tác vụ chạy song song có thể cộng lại lớn hơn thời gian thực tế của câu SQL. Những lần chạy dưới ngưỡng slow log vẫn có thể hiện trong SQL Statements. [Slow Queries](https://docs.pingcap.com/tidb/stable/dashboard-slow-query/) |
| Tải có dồn vào một bảng hoặc index? | **Key Visualizer.** Trục ngang là thời gian, trục dọc là các dải key. Xem riêng read và write. Một dải sáng kéo dài ở cùng vùng key là dấu hiệu để kiểm tra hotspot. Di chuột để tìm bảng hoặc index, rồi đối chiếu với hot Regions và tải từng TiKV ở Grafana. [Key Visualizer](https://docs.pingcap.com/tidb/stable/dashboard-key-visualizer/) |
| Có thay đổi nào trùng thời điểm sự cố? | **Cluster Diagnostics** và **Search Logs.** So khoảng sự cố với khoảng bình thường. Dùng báo cáo để tìm dấu hiệu như plan thay đổi, rồi xác nhận với log và metrics của đúng node. Giới hạn phạm vi log theo thành phần và thời gian. [Diagnostic Report](https://docs.pingcap.com/tidb/stable/dashboard-diagnostics-report/) · [Search Logs](https://docs.pingcap.com/tidb/stable/dashboard-log-search/) |

Khi đọc plan, bắt đầu từ operator dùng nhiều thời gian hoặc xử lý nhiều dòng. Tìm bảng/index được truy cập, dấu hiệu scan lớn, chênh lệch giữa số dòng ước tính và thực tế nếu có, cùng thời gian chờ khóa hay đọc KV. Ưu tiên plan đã ghi trong Slow Queries hoặc dùng `EXPLAIN` để xem plan. `EXPLAIN ANALYZE` thực thi câu lệnh, kể cả thao tác ghi của DML. Chỉ dùng trên môi trường kiểm thử hoặc theo quy trình thay đổi production đã phê duyệt. [EXPLAIN ANALYZE](https://docs.pingcap.com/tidb/stable/sql-statement-explain-analyze/)

## Khoanh vùng theo triệu chứng

| Dấu hiệu | Kiểm tra tiếp |
|---|---|
| p99 tăng, CPU TiDB tăng trên một vài node | So QPS, kết nối và CPU theo TiDB instance. Kiểm tra phân phối kết nối qua load balancer và dùng Top SQL trên node nóng. Nếu thời gian compile tăng, xem SQL digest và plan trước khi đổi index hoặc cấu hình. |
| Query/commit chậm, KV request latency tăng | Xem dashboard **TiKV** theo store. Đối chiếu CPU, I/O latency, dung lượng đĩa, gRPC/Coprocessor và các pha ghi Raft. Kiểm tra lỗi mạng hoặc tải lệch trước khi quyết định scale hay di chuyển dữ liệu. |
| Latency tăng trên nhiều TiDB, thời gian chờ TSO tăng | Xem **PD**. Kiểm tra TSO latency, PD leader/leader changes và khả năng kết nối giữa các thành phần. Đối chiếu với lần restart, bảo trì hoặc gián đoạn mạng trong cùng khung giờ. |
| Một TiKV nóng trong khi các store còn lại rảnh | Xem hot Regions và Key Visualizer. Khoanh bảng/index và kiểu read/write. Nếu vấn đề dồn vào một dải key nhỏ, cần đánh giá mẫu truy cập và thiết kế key trước khi kỳ vọng thêm node sẽ giải quyết. |
| Ứng dụng chậm nhưng TiDB query latency ổn định | So thời gian chờ connection pool, mạng, proxy, retry và thời gian giữa các câu SQL trong transaction. Đối chiếu trace ứng dụng với cùng khung giờ ở Grafana. |

Các dấu hiệu trên là điểm bắt đầu để kiểm tra. Chốt nguyên nhân bằng metrics theo instance, SQL digest/plan hoặc log trong đúng cửa sổ sự cố. [Phân rã latency của PingCAP](https://docs.pingcap.com/tidb/stable/performance-tuning-methods/) · [TiDB scheduling](https://docs.pingcap.com/tidb/stable/tidb-scheduling/)

## Theo dõi thường xuyên ở production

| Phạm vi | Điều cần theo dõi |
|---|---|
| **Ứng dụng và TiDB** | p95/p99 và error rate theo luồng quan trọng, QPS, số kết nối, CPU/memory theo instance, restart/OOM và lỗi transaction. Đặt cảnh báo theo SLO và đo bằng cửa sổ đủ dài để lọc dao động ngắn. |
| **TiKV và PD** | Store down/unreachable, dung lượng còn trống **từng store**, tốc độ tăng dung lượng, độ trễ I/O, Regions thiếu replica hoặc có pending/down peers kéo dài, PD leader thay đổi bất thường và TSO latency. Trong lúc scale/rebalance, theo dõi xu hướng phục hồi của Region health và khả năng phục vụ ứng dụng. |
| **Monitoring và on-call** | Theo dõi scrape target bị mất và thử đường gửi của Alertmanager đến người trực. Dashboard trống có thể là lỗi quan sát. Dùng rule của PingCAP làm điểm xuất phát rồi điều chỉnh theo SLO, tải và kế hoạch tăng dung lượng của cụm. |
| **Sau thay đổi** | Sau rollout, DDL, scale hay nâng cấp, so lại latency/lỗi với baseline. Xác nhận các instance cần thiết đang phục vụ, Region health ổn định và dung lượng còn đủ. Lưu mốc triển khai trong Grafana hoặc nhật ký sự cố. |

[Bộ alert của PingCAP](https://docs.pingcap.com/tidb/stable/alert-rules/) · [Kiểm tra trạng thái cluster](https://docs.pingcap.com/tidb/stable/post-installation-check/)

- **HA và capacity.** Lab trong repo có một PD, một TiKV, một TiDB và một AZ. Với production, thiết kế cụm theo yêu cầu chịu lỗi, thường có ít nhất ba PD, ba TiKV và hai TiDB sau load balancer. Phân bố node và replica theo vùng lỗi thực tế, xác minh nhãn topology và placement rules. Đo tải và dự trù dung lượng khi một node hoặc một AZ bị mất. [Yêu cầu phần cứng](https://docs.pingcap.com/tidb/stable/hardware-and-software-requirements/) · [Phân bố replica theo topology](https://docs.pingcap.com/tidb/stable/schedule-replicas-by-topology-labels/)
- **Backup và khả năng phục hồi.** Theo dõi lần backup thành công gần nhất, tiến độ log backup nếu dùng PITR và thời điểm mới nhất có thể phục hồi. Test restore định kỳ trên cụm riêng và ghi lại RPO/RTO thực đo. [Backup và PITR](https://docs.pingcap.com/tidb/stable/br-pitr-guide/)
- **Quyền truy cập và dữ liệu chẩn đoán.** Giữ Dashboard và cổng PD `2379` trong mạng quản trị. Dùng tài khoản theo vai trò, quản lý mật khẩu quản trị và giới hạn nơi lưu log/SQL xuất từ Dashboard. Slow query log có thể chứa câu SQL và giá trị tham số. [Bảo mật Dashboard](https://docs.pingcap.com/tidb/stable/dashboard-ops-security/) · [Dữ liệu Slow Queries](https://docs.pingcap.com/tidb/stable/dashboard-slow-query/)

## Ví dụ ca trực

**p99 tăng từ 80 ms lên 450 ms sau deploy, QPS ổn định.** Lấy một khoảng trước và sau deploy. Trong Performance Overview, nếu KV read latency tăng, mở dashboard TiKV để xem vấn đề nằm ở một store hay nhiều store. Nếu chỉ một store nóng, xem hot Regions và Key Visualizer. Nếu nhiều store cùng tăng và SQL Statements cho thấy một digest có plan mới, mở Slow Queries để xác nhận số key quét và operator thay đổi. Ghi lại mốc thời gian, instance hoặc store, SQL digest và plan trước/sau để người trực đánh giá phương án giảm tải hay rollback.
