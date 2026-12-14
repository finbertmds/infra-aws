# Kiểm tra TiDB, TiKV và PD bằng Grafana

Mở **Performance Overview** đầu tiên. Dashboard này đặt tải SQL, độ trễ, thời gian chờ TiKV và PD trên cùng một trục thời gian. Dùng **TiDB-Summary** khi cần xem nhanh tải SQL trong ca trực, rồi mở **TiDB**, **TiKV-Details** hoặc **PD** khi đã biết cần kiểm tra thành phần nào. Hướng dẫn dành cho TiDB Self-Managed 8.5.x triển khai bằng TiUP. Tên dashboard có thể kèm tên cluster hoặc dùng `Performance_overview`, nên tìm theo từ khóa. [Bộ dashboard của TiDB](https://docs.pingcap.com/tidb/stable/grafana-tidb-dashboard/) · [Performance Overview](https://docs.pingcap.com/tidb/stable/grafana-performance-overview-dashboard/)

## Mở dashboard và chọn dữ liệu

1. Vào **Dashboards**, tìm `Performance Overview`, rồi chọn dashboard của đúng cluster. Kiểm tra Prometheus datasource và bộ lọc cluster/instance nếu dashboard có các lựa chọn này. Bắt đầu với tất cả instance của cluster, sau đó lọc riêng node có dấu hiệu bất thường.
2. Chọn **Last 30 minutes** để kiểm tra phiên lab hoặc sự cố đang diễn ra. Khi điều tra một sự cố đã qua, dùng khoảng thời gian **tuyệt đối** và cùng múi giờ trên Grafana, TiDB Dashboard và dashboard ứng dụng. Giữ thêm vài phút trước và sau sự cố để thấy thay đổi. Mở rộng ra 24 giờ hoặc vài ngày khi kiểm tra xu hướng dung lượng.
3. Rê chuột vào điểm bất thường để xem giá trị, thời điểm và nhãn instance trong legend. Khi đối chiếu nhiều dashboard, giữ cùng khoảng thời gian và cùng bộ lọc. Đọc đơn vị trên trục và trong tooltip trước khi so sánh các panel. [Cách dùng bộ lọc và khoảng thời gian trong Grafana](https://grafana.com/docs/grafana/latest/visualizations/dashboards/use-dashboards/#set-dashboard-time-range)

Trong lab, có thể mở [Grafana qua tunnel](operations-tidb.md#bật-monitoring-và-top-sql), chạy vài truy vấn SQL qua tunnel SQL rồi làm mới **QPS** để kiểm tra dữ liệu đang đến. Khi lab không có lưu lượng, QPS có thể về 0 và biểu đồ percentile có thể trống.

## Performance Overview — thứ tự xem

| Xem trước | Cách đọc |
|---|---|
| **QPS** và **Duration** (`avg`, `99`) | So tải và độ trễ trong cùng cửa sổ. QPS đi ngang nhưng p99 tăng cho thấy phần đuôi độ trễ xấu đi. Kiểm tra thêm tỷ lệ lỗi và timeout phía ứng dụng. Với cụm nhiều node, dùng đường p99 cấp cluster để đánh giá toàn cụm và p99 theo instance để tìm node lệch. |
| **Database Time by SQL Type** và **Database Time by SQL Phase** | Xem kiểu câu lệnh nào chiếm thời gian, rồi tìm pha `get token`, `parse`, `compile` hoặc `execute` tăng so với baseline. Database time cộng thời gian của các request chạy đồng thời. QPS tăng có thể kéo database time lên dù latency mỗi request ổn định. |
| **SQL Execute Time Overview** | Xác định phần tăng nằm ở đọc KV (`Get`/`Cop`), ghi KV (`Prewrite`/`Commit`), chờ khóa hay TSO. So với thời điểm p99 bắt đầu tăng để chọn dashboard cần mở tiếp. |
| **TiDB CPU**, **TiKV CPU/IO MBps** và **PD TSO Wait/RPC Duration** | Đọc CPU trung bình cùng giá trị cao nhất và độ lệch giữa instance. Khi KV latency tăng, xem `Avg TiDB KV Request Duration` cùng `Avg TiKV GRPC Duration` rồi mở TiKV. Khi TSO wait/RPC tăng, mở PD để so thời gian xử lý phía PD. |

[Ý nghĩa từng biểu đồ Performance Overview](https://docs.pingcap.com/tidb/stable/grafana-performance-overview-dashboard/)

## TiDB — tầng SQL

| Nhóm | Biểu đồ và tín hiệu cần xem |
|---|---|
| **Query Summary / Query Detail** | **QPS**, **Duration 95/99 By Instance**, **Failed Query OPM Detail**. Tìm instance có p99 hoặc lỗi cao hơn các node khác. Phân loại lỗi theo mã, ví dụ xung đột khóa chính hay lỗi cú pháp, rồi đối chiếu log và timeout phía ứng dụng. `OPM` là số lần mỗi phút. |
| **Server** | **CPU Usage**, **Memory Usage**, **Connection Count**, **Uptime**, **Panic And Critical Error**. Kết nối và CPU dồn vào một node thì kiểm tra cách load balancer và connection pool phân phối tải. Uptime reset cùng lỗi hoặc bộ nhớ tăng mạnh thì kiểm tra log TiDB và sự kiện OOM/restart ở máy chủ. |
| **Khi cần truy đến câu SQL** | Với `compile` hoặc CPU tăng, tìm SQL digest và execution plan trong **SQL Statements** và **Top SQL**. Với một lần chạy chậm cụ thể, xem **Slow Queries** tại đúng thời điểm. |

[Các biểu đồ TiDB](https://docs.pingcap.com/tidb/stable/grafana-tidb-dashboard/) · [Cách đọc các trang SQL trong TiDB Dashboard](dashboard-production.md#chọn-trang-theo-câu-hỏi)

## TiKV — tầng lưu trữ

| Nhóm | Biểu đồ và tín hiệu cần xem |
|---|---|
| **Cluster** | **Available size**, **Capacity size**, **CPU**, **Memory**, **IO utilization**, **QPS**, **leader** và **Region**. Xem từng store để phát hiện ổ sắp đầy hoặc tải lệch. Nếu leader count tương đương mà một store nóng hơn, so lưu lượng và hot Regions vì mỗi Region có thể mang tải khác nhau. |
| **Errors / gRPC** | **Server is busy**, **Critical error**, **Errps** và latency gRPC. So theo loại request và instance để phân biệt read chậm với `prewrite`/`commit` chậm. Khi `Server is busy` tăng, đối chiếu thêm write stall, hàng đợi, CPU và I/O. |
| **Raft / RocksDB / Disk Performance** | Khi ghi chậm, xem thời gian append/commit/apply của Raft và write stall/compaction của RocksDB. Đối chiếu **Disk Performance** hoặc metrics volume của cloud. Throughput thấp vẫn có thể đi kèm I/O latency cao, ví dụ khi bị giới hạn IOPS hoặc có hàng đợi. |

[Các biểu đồ TiKV](https://docs.pingcap.com/tidb/stable/grafana-tikv-dashboard/) · [Phân rã độ trễ ghi](https://docs.pingcap.com/tidb/stable/grafana-performance-overview-dashboard/#append-log-duration-commit-log-duration-and-apply-log-duration)

## PD — TSO, placement và Region health

| Nhóm | Biểu đồ và tín hiệu cần xem |
|---|---|
| **PD role / TSO / etcd** | Xác định leader và đối chiếu cảnh báo đổi leader với thời điểm sự cố. So **PD Server TSO handle time and Client recv time** với **PD TSO Wait/RPC Duration** từ Performance Overview. Nếu phía client tăng mà xử lý phía PD ổn định, kiểm tra đường mạng và hàng đợi phía client. Nếu cùng tăng, xem tài nguyên của PD leader, **WAL fsync duration** và **Peer round trip time**. |
| **Region health** | Theo dõi `pending`, `down` và `missing` peers. Trong khi scale hoặc bảo trì, xem số lượng có giảm dần sau thay đổi. Nếu thiếu replica kéo dài hoặc số Region lỗi tiếp tục tăng, kiểm tra store bị mất, dung lượng, mạng và placement rules. |
| **Store / Hot Read / Hot Write** | So **Store available**, **Store leader count**, **Store Region count** và phân bố hot Regions theo store. Nếu tải dồn vào một dải key, mở **Key Visualizer** để xác định bảng/index rồi đối chiếu SQL đang chạy. |

[Các biểu đồ PD](https://docs.pingcap.com/tidb/stable/grafana-pd-dashboard/) · [Cảnh báo leader và Region của PingCAP](https://docs.pingcap.com/tidb/stable/alert-rules/)

## Khi panel hiển thị `No data`

Kiểm tra lại thời gian, cluster, instance và datasource. Nếu có quyền **Explore**, chọn đúng Prometheus và chạy `up` để kiểm tra target đang được scrape. `up = 1` nghĩa là lần scrape thành công, `up = 0` nghĩa là scrape thất bại. Nếu target không có trong kết quả, kiểm tra **Prometheus → Status → Targets** và cấu hình discovery/scrape. Nếu target vẫn khỏe nhưng riêng panel trống, kiểm tra bộ lọc, truy vấn của panel và có đủ lưu lượng để tính chỉ số đó hay không. Cluster lab có thể chủ động dừng giữa các phiên, nên đối chiếu với giờ bật lab. [Prometheus và metric `up`](https://prometheus.io/docs/concepts/jobs_instances/) · [Grafana Explore](https://grafana.com/docs/grafana/latest/visualizations/explore/)

## Quy trình ca trực production

- **Đầu ca.** Kiểm tra p95/p99, tỷ lệ lỗi ứng dụng, instance/target đang mất, TiKV store có ít dung lượng nhất và trend Region health. Xác nhận Alertmanager hoặc hệ thống cảnh báo đang chuyển cảnh báo tới người trực. Cảnh báo theo SLO và baseline của cluster, ưu tiên xu hướng kéo dài hoặc ảnh hưởng người dùng. [Bộ alert TiDB](https://docs.pingcap.com/tidb/stable/alert-rules/)
- **Khi có sự cố.** Lưu link dashboard với khoảng thời gian tuyệt đối và bộ lọc instance. Ghi module tăng trước, mã lỗi, SQL digest hoặc store cụ thể và thay đổi gần nhất. Ví dụ p99 tăng cùng `Prewrite` và `Commit` thì kiểm tra TiKV ghi trước, rồi đối chiếu Raft và đĩa để xem vấn đề chỉ ở một store hay toàn cụm.
- **Sau thay đổi.** So p99, error rate và QPS với khoảng baseline có tải tương tự. Kiểm tra lại mục đã báo lỗi và Region health. Nếu metrics chưa hồi phục, tiếp tục theo dõi cùng cửa sổ và bộ lọc đã dùng để chẩn đoán.

Xem thêm [hướng dẫn TiDB Dashboard cho production](dashboard-production.md) để truy từ metrics đến câu SQL, execution plan và log.
