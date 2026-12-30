# Tennis

App iOS (17 trở lên) cắt pha bóng, vẽ đường bóng, phân tích lỗi và tính điểm. Mọi xử lý chạy trên máy, không cần mạng.

- `TennisCore/`: phần tính toán thuần Swift. `cd TennisCore && swift test`
- `TennisApp/`: giao diện SwiftUI, đọc video, Vision.
- `.github/workflows/ipa.yml`: build IPA chưa ký.

Thử phần cắt pha với video thật mà không cần iPhone:

    ffmpeg -i tran.mp4 -vn -ac 1 -ar 16000 -f f32le - | swift run -c release rallycut

Thử phần tự tìm sân (1 hình mỗi phút):

    ffmpeg -i tran.mp4 -vf fps=1/60,scale=1920:1080,extractplanes=y -f rawvideo - | swift run -c release rallycut court 1920 1080

## Quay và xử lý

- `Recorder.swift`: quay 1080p60 HEVC, ghi từng đoạn 10 giây; video dở dang được khôi phục khi mở app. Máy ảo không có camera nên phần này chỉ thử được trên iPhone.
- `WorkQueue.swift`: cắt pha, tìm sân, phân tích; lưu sau mỗi pha. iOS 26 chạy tiếp khi rời app, iOS 17-25 tạm dừng sau khoảng nửa phút và làm tiếp khi mở lại.

## Giới hạn cần nhớ


- Cắt pha dựa trên tiếng bóng. Sân bên cạnh sát máy, gió mạnh hoặc nhạc to sẽ gây nhầm.
- Độ cao, độ sâu, tốc độ và kiểu xoáy là ước lượng từ một máy quay đứng yên, cần đánh dấu 4 góc sân và phải thấy điểm nảy.
- Chỉ phân tích tư thế người ở nửa sân gần máy quay.
- Các ngưỡng mới được thử bằng dữ liệu giả lập, chưa phải video thật.
