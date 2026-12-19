# tu106-and-tu116-fuse-map: kiểm tra tính khả thi của việc mở xuất hình, pcie gen 3 và thay đổi device id cho 30hx và 40hx
-Xin chào mọi người, như tiêu đề thì em đang kiểm tra tính khả thi của việc mở khóa xuát hình, pcie gen 3 và thay đổi device id cho 30hx và 40hx.  
-Từ nghiên cứu của Kate về mở khóa tính năng của CMP 170HX [Using voltage glitching to unleash the A100 in my mining card](https://blog.kate.land/posts/using-voltage-glitching-to-unlock-the-a100/), thì em đoán rằng ta có thể mở khóa xuất hình và pcie gen 3 thông qua "fuseless fuse".  
-Về chi tiết cách thức để mở khóa thì em xin phép không giải thích vì nó khá dài vả lại em cũng chưa hiểu hết các chi tiết về chủ đề này. Nếu mọi người muốn tìm hiểu thì có thể đọc blog của Kate [Using voltage glitching to unleash the A100 in my mining card](https://blog.kate.land/posts/using-voltage-glitching-to-unlock-the-a100/) hoặc xem video này [Tricking an NVIDIA GPU Into Hacking Itself
](https://www.youtube.com/watch?v=CDCFbqKgI_w).  
-Nhưng những điều em nói ở trên chưa thể khẳng định được vì chưa có đủ thông tin. Bởi vậy em cần thêm dữ kiện từ các vga khác cùng chip với 30hx và 40hx(tu106 và tu116). Vì vậy em muốn nhờ sự giúp đỡ của mọi người để tạo ra "fuse map" hoàn chỉnh cho 2 con chip này.  
-Mọi người có thể giúp em bằng cách in ra cấu hình fuse của của gpu mình miễn là cùng chip với 30hx và 40hx là được.    
-Em ưu tiên card "chính đạo" trước ạ(gtx 1660, 1660 super, 1660 ti, ...; rtx 2060, 2060 super, 2070, ...). Nhưng nếu mọi người dùng 30hx/40hx thì cũng có thể gửi được nhé.  

# Mục tiêu của repo này:
-Chứng minh tính khả thi của dự án thông qua việc chứng minh các tính năng như: nhân xuất hình, pcie, device id,... được trỏ đến bởi fuseless fuse.  
-Là tài liệu tham khảo sau này cho những ai có hứng thú với dự án này.  

# Tình trạng dự án: unlock pcie gen 3 là có thể trên 40hx
-Cảm ơn vmc_minh đã cung cấp fuse của 40hx và các con rtx cho bọn em  
-Cảm ơn [Cyridd](https://github.com/Cyridd) đã decode được các fuse của 40hx giúp chúng em(https://github.com/Cyridd/cmpunlocker/blob/main/docs/research/PCIE_GEN3_CMP40HX_RESEARCH.md).  
-Từ decode của Cyridd thì có thể thấy các chức năng liên quan đên pcie gen 3 đều được "fuseless fuse" trỏ vào

# Hưỡng dẫn
*Windows  
-Đầu tiên mọi người tải công cụ ssdiag ở trên trang [nv-uefi-unlocker](https://github.com/physicsdolphin/nv-uefi-unlocker), nó ở phần Releases, vuốt xuống dưới là thấy ấy ạ.  
-Sau đó chạy lệnh này trên cmd(chạy dưới quyền admin): “ssdiag-x86_64-windows-x.x.x.exe --fuserows --fuse-window --fuse-json fuse.json”(cái chỗ chữ x mọi người thay bằng phiên bản của ssdiag nhé).  
-Nó sẽ tạo ra file fuse.json, mọi người gửi lên github issue là được ạ.  

*Linux  
-Đầu tiên mọi người tải file tu106_dump.sh hoặc tu116_dump.sh.  
-Nếu mọi người lo lắng tính bảo mật thì có thể dùng AI hoặc tự kiểm tra cũng được, code không dài lắm đâu(thật ra cái này là từ tool của bên [tu102-fuse-map](https://github.com/lx52534/tu102-fuse-map/tree/main) em nhờ Claude-AI viết lại cho tu106 với tu116, mọi người thông cảm, em không rành viết code về mảng này lắm:v).   
-Chạy lệnh "chmod +x ./tu1x6_fuse_dump.sh".    
-Chạy lệnh "sudo bash ./tu1x6_fuse_dump.sh".  
-Sau đó nó sẽ ra file ~/tu116_fuse_results/SEND_THIS_FILE.txt hoặc ~/tu106_fuse_results/SEND_THIS_FILE.txt, mọi người gửi qua github issue lên cho em là được ạ.  
    
-Em xin chân thành cảm ơn sự giúp đỡ của mọi người.  
(Đây là lần đầu em tạo github repository nên còn nhiều bỡ ngỡ, mọi người thông cảm giúp em nhé).  
