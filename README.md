# tu106-and-tu116-fuse-map: Tìm cách mở xuất hình và pcie gen 3 cho 30hx và 40hx
-Xin chào mọi người, như tiêu đề thì em đang tìm cách để mở khóa xuát hình và pcie gen 3 cho 30hx và 40hx.  
-Từ nghiên cứu của Kate về mở khóa tính năng của CMP 170HX [Unlock 170HX](https://blog.kate.land/posts/using-voltage-glitching-to-unlock-the-a100/), thì em đoán rằng ta có thể tận dụng "fuseless fuse" để mở khóa xuất hình và pcie gen 3  
-Nhưng điều này em chưa thể khẳng định được vì vậy em cần thêm dữ kiện từ các vga khác cùng chip với 30hx và 40hx(tu106 và tu116). Vì vậy em muốn nhờ sự giúp đỡ của mọi người để tạo ra "fuse map" hoàn chỉnh cho 2 con chip này.  
-Mọi người có thể giúp em bằng cách in ra cấu hình fuse của của gpu mình miễn là cùng chip với 30hx và 40hx là được  
-Em ưu tiên card "chính đạo" trước ạ(gtx 1660, 1660 super, 1660 ti, ...; rtx 2060, 2060 super, 2070, ...).  
# Hưỡng dẫn
-Đầu tiên mọi người tải file tu106_dump.sh hoặc tu116_dump.sh(Nếu mọi người dùng windows thì dùng linux usb-live giúp em, tool này chỉ chạy trên linux thôi ạ:v)  
-Nếu mọi người lo lắng tính bảo mật thì có thể dùng AI hoặc tự kiểm tra cũng được, code không dài lắm đâu(thật ra cái này là từ tool của bên [tu102-fuse-map](https://github.com/lx52534/tu102-fuse-map/tree/main) em nhờ Claude-AI viết lại cho tu106 với tu116, mọi người thông cảm, em không rành viết code về mảng này lắm)  
-Sau đó chạy sẽ ra file "Send this file", mọi người gửi qua github issue lên cho em là được ạ  
-Em xin chân thành cảm ơn sự giúp đỡ của mọi người  
(Đây là lần đầu em tạo github repository nên còn nhiều bỡ ngỡ, mọi người thông cảm giúp em nhé)  
