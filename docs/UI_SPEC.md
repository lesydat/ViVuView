# ViVuView — Yêu cầu giao diện

Xem [PLAN.md](PLAN.md) cho phạm vi, [TECH_SPEC.md](TECH_SPEC.md) cho kỹ thuật.

Tham chiếu: LilyView (cửa sổ chỉ có ảnh, cử chỉ, hiệu ứng chuyển ảnh), Pixea (status bar, panel thông tin, hàng thumbnail). Pixea đã cài trên máy; khi làm từng phần liên quan thì mở Pixea đối chiếu, các kích thước dưới đây là điểm khởi đầu.

## 1. Nguyên tắc

- Ảnh là giao diện. Mọi thành phần khác (thanh tiêu đề, status bar, filmstrip, panel) mặc định ẩn, chỉ hiện khi cần, và không bao giờ làm ảnh nhảy vị trí.
- Mọi thao tác phản hồi trong 1 frame; việc nặng chạy nền, hình mờ hiện trước rồi nét dần.
- Các lớp phủ (thanh tiêu đề, status bar, filmstrip, panel) dùng vật liệu kính của hệ thống trên macOS 26 trở lên và nền mờ tối trên macOS 14–15; bố cục và kích thước giống nhau ở mọi phiên bản. Chữ trắng. Cửa sổ Settings theo chế độ sáng/tối của hệ thống.
- Giao diện đa ngữ (mục 12), mặc định theo ngôn ngữ hệ thống, không có thì tiếng Anh. Chuỗi trong tài liệu này là bản tiếng Việt.
- Mọi thời lượng, kích thước nằm trong `Tuning.swift`.

## 2. Cửa sổ xem ảnh

```
        (rê chuột vào cửa sổ → hai thanh hiện ra, phủ lên ảnh)
┌────────────────────────────────────────────────────────────┐
│ ● ● ●            IMG_0421.CR3                    ⓘ  ▦  ▭  │ ← thanh tiêu đề, 28pt
│                                                            │
│                                                            │
│                          ẢNH                               │
│                                                            │
│                                                            │
│ 12/384 · 6000×4000 · 24,5 MB · 150% · 14/03/2026 09:12 · ƒ/2.8 1/250s ISO 200 35mm │ ← status bar, 24pt
└────────────────────────────────────────────────────────────┘
```

### 2.1 Khung cửa sổ
- `NSWindow` có `.titled, .fullSizeContentView, .closable, .miniaturizable, .resizable`; thanh tiêu đề trong suốt, ẩn tiêu đề chuẩn. Bo góc và bóng theo hệ thống. Nền theo Settings → Nền (cửa sổ, view nội dung và lớp Metal cùng một màu, áp dụng ngay từ khung hình đầu).
- Gắn một `NSToolbar` rỗng, kiểu `.unifiedCompact`, không vạch ngăn: nút đèn giao thông thụt vào khỏi góc theo kiểu hệ thống hiện tại mà thanh tiêu đề vẫn thấp (cửa sổ chỉ có thanh tiêu đề thì nút nằm sát góc). Toolbar không vẽ gì, click dưới nó vẫn tới ảnh. Giữ toolbar cả khi fullscreen (ẩn/hiện nó quanh fullscreen làm thanh tiêu đề đổi chiều cao sau đó).
- Fullscreen: thanh tiêu đề (có toolbar) tự ẩn cùng thanh menu (`autoHideToolbar`), chỉ trượt xuống khi đưa chuột lên đỉnh màn hình, và khi đó có đủ nút đèn giao thông cùng tiêu đề `tên file — ViVuView` (ở chế độ cửa sổ tiêu đề hệ thống bị ẩn, thanh tiêu đề hover hiện tên file).
- Vào/thoát fullscreen không tính là người dùng tự kéo giãn cửa sổ: thoát ra cửa sổ vẫn tự co theo ảnh.
- Một cửa sổ chính duy nhất; mở file khác thì thay nội dung.
- **Vị trí:** mở app hoặc mở một file (⌘O, Finder, kéo-thả) thì cửa sổ nằm đúng giữa vùng khả dụng của màn hình (không dùng `NSWindow.center()`, vốn đặt cao hơn giữa).
- **Kích thước theo ảnh:** ảnh nhỏ hơn vùng khả dụng → cửa sổ đúng 100% (theo chế độ Point/Pixel, mục 3); lớn hơn → thu vừa vùng khả dụng. Vùng khả dụng = `visibleFrame` của màn hình trừ chiều cao filmstrip nếu đang hiện. Tối thiểu 320×240pt (ảnh nhỏ hơn thì canh giữa trên nền đen).
- Chuyển ảnh: tâm cửa sổ giữ nguyên, kẹp trong vùng khả dụng.
- Zoom ở chế độ cửa sổ: cửa sổ lớn dần theo ảnh tới khi chạm vùng khả dụng, sau đó ảnh pan bên trong.
- Người dùng tự kéo giãn cửa sổ → "khung cố định": các ảnh sau fit trong khung đó. Trở về tự co theo ảnh bằng mục menu **Cửa sổ → Theo kích thước ảnh** (có dấu tích; trong menu chuột phải là **Cửa sổ theo cỡ ảnh**, vì ở đó không có menu Cửa sổ làm ngữ cảnh); nhấn `\` hai lần liên tiếp là lối tắt cho cùng việc đó.
- Kéo chuột: đang fit → di chuyển cửa sổ; đang zoom → pan ảnh.
- Fullscreen (`F`): nền đen, ảnh fit; mọi thao tác như cũ.

### 2.2 Thanh tiêu đề (hover)
- **Khi nào hiện** (Settings → Hiển thị → Thanh tiêu đề):
  - *Khi rê chuột* (mặc định): hiện khi chuột ở trong cửa sổ và vừa di chuyển thật; ẩn sau 2s chuột đứng yên hoặc khi chuột rời cửa sổ. Fade 150ms.
  - *Luôn hiện*: luôn trên màn hình ở chế độ cửa sổ, vẫn phủ lên ảnh (che phần trên ảnh, không đẩy ảnh). Fullscreen vẫn như mục 2.1 (thanh hệ thống trượt xuống khi đưa chuột lên đỉnh); Gallery dùng thanh riêng (mục 8).
  - Không có *Không bao giờ* (khác thanh trạng thái): thanh này giữ nút đèn giao thông và nút ⓘ ▦ ▭, ẩn hẳn thì cửa sổ không còn nút đóng/thu nhỏ nhìn thấy được.
- Chuyển ảnh mà chuột đứng yên trên cửa sổ thì **không** hiện thanh tiêu đề và status bar: cửa sổ đổi cỡ/dời chỗ dưới con trỏ sinh sự kiện chuột vào/di chuyển giả, chỉ tính khi toạ độ con trỏ trên màn hình đổi.
- Trái: 3 nút đèn giao thông chuẩn. Giữa: tên file; khi đang lọc (mục 8.1) có thêm chip `🔍 đà lạt ✕` ngay sau tên: bấm chữ để sửa bộ lọc (mở Gallery với ô lọc), bấm ✕ để bỏ lọc. Cửa sổ hẹp thì tên file bị cắt trước chip. Phải: 3 nút biểu tượng: ⓘ panel thông tin, ▦ gallery, ▭ filmstrip.
- Nền kính mờ, cao bằng thanh tiêu đề hệ thống có toolbar gọn (40pt trên macOS 27, tối thiểu 28pt; đo khi ở cửa sổ, giữ nguyên qua fullscreen) để nút nằm giữa dải, phủ lên ảnh (không đẩy ảnh).
- **Bóng quanh chữ:** chữ và biểu tượng trên thanh tiêu đề, thanh trạng thái (§2.3), nhãn zoom và thanh trên của Gallery (§8) luôn trắng, có quầng tối bao quanh để đọc được cả trên ảnh sáng lẫn ảnh nửa sáng nửa tối. Quầng là hai bóng chồng nhau (một bóng 0,8pt sát từng nhãn/nhóm nút, một bóng rộng hơn phủ cả nội dung thanh; một bóng đen 100% vẫn quá nhạt trên ảnh trắng ở Độ tối 0%), đậm nhạt theo Độ tối của các thanh (§10): Độ tối 0% (kính gần như trong, trên ảnh trắng nền thanh gần như trắng) thì đen 100%, bóng rộng 1,5pt; Độ tối 80% thì đen 45%, bóng rộng 2pt; ở giữa nội suy tuyến tính (`Tuning`); đổi Độ tối thì quầng đổi ngay. Không đổi màu chữ theo ảnh: đo độ sáng trung bình dưới thanh sai khi ảnh nửa sáng nửa tối. Một bóng lớp chung cho cả nội dung thanh, raster hoá nên chỉ vẽ lại khi chữ đổi, không theo từng khung hình của ảnh bên dưới.

### 2.3 Thanh trạng thái (status bar)
- Một dòng, cao 24pt, sát đáy cửa sổ, phủ lên ảnh, nền kính mờ, chữ 11pt dạng số đơn cách (monospaced digits).
- **Khi nào hiện** (Settings → Hiển thị → Thanh trạng thái):
  - *Khi rê chuột* (mặc định): hiện/ẩn cùng lúc với thanh tiêu đề.
  - *Luôn hiện*.
  - *Không bao giờ*.
  - Chế độ *Khi rê chuột*, khi bật Settings → Hiển thị → "Bấm vào ảnh để ghim thanh trạng thái" (**mặc định tắt**): **click một lần lên ảnh** để ghim/bỏ ghim status bar (đang ghim thì luôn hiện cho tới khi click lại). Click chỉ tính khi không kéo, không phải double-click và không phải cú click đưa cửa sổ lên trước (cửa sổ đang ở sau). Đang ghim thì status bar có biểu tượng ghim ở mép phải.
- **Nội dung**, cách nhau bằng ` · `, theo thứ tự ưu tiên; cửa sổ hẹp thì bỏ dần từ phải sang:
  1. Vị trí trong thư mục: `12/384`; khi đang lọc là vị trí trong các ảnh khớp, kèm `Lọc: “đà lạt”` ngay sau
  2. Kích thước pixel: `6000×4000`
  3. Dung lượng: `24,5 MB`
  4. Mức zoom: `150%` (ghi `Fit` khi đang fit)
  5. Ngày chụp (EXIF), không có thì ngày sửa file
  6. Thông số chụp nếu có: `ƒ/2.8 1/250s ISO 200 35mm`
  7. Máy ảnh: `Canon EOS R5`
  8. Trạng thái đặc biệt: `đang nạp…`, `tối đa 1/2` (ảnh bị giới hạn độ phân giải), `kéo giãn` (ảnh 16-bit), `khung 3/24` (ảnh động)
- Tên file không lặp ở status bar (đã có ở thanh tiêu đề); ở fullscreen, nơi thanh tiêu đề chỉ hiện khi đưa chuột lên đỉnh màn hình, tên file đứng đầu status bar.
- Khi mức zoom đang hiện thay đổi mà status bar không được giữ trên màn hình (Settings là "Không bao giờ", hoặc "Khi rê chuột" mà chưa ghim bằng click): hiện một nhãn nhỏ mức zoom ở góc dưới phải trong 1s, nằm trên status bar. Áp dụng cho mọi nguyên nhân với cùng một ảnh: phím, chuột, pinch, và khi đang fit mà vùng ảnh đổi cỡ (dải ảnh đẩy cửa sổ lên, toàn màn hình, info panel, kéo cỡ cửa sổ); status bar cũng cập nhật theo. Đúng ở 100% của chế độ kia (§3) thì status bar và nhãn ghi thêm, ví dụ "67% (100% Pixel)", "Vừa 150% (100% Point)" (Point/Pixel giữ nguyên như ở Settings); màn vẽ ở 1× thì hai chế độ trùng nhau, không ghi. Không hiện khi chuyển sang ảnh khác (ảnh khác có fit khác, không phải tin cần báo) và khi Gallery mở. Kể cả khi status bar đang hiện vì vừa rê chuột: nó ẩn 2s sau lần di chuột cuối, có khi ngay sau lúc zoom, và trước đây khi đó mức zoom không hiện ở đâu cả. Cùng nhãn đó (rộng theo chữ) báo khi ←/→ dừng ở ảnh khớp đầu/cuối lúc đang lọc: "Hết ảnh khớp · ⇧⌘F để xem cả thư mục".

## 3. Chế độ render Point / Pixel

- **Point (mặc định):** 100% = 1 pixel ảnh ứng với 1 point. Trên màn Retina 2×, ảnh 1200×800 hiển thị 1200×800pt (2400×1600 pixel màn hình), cùng cỡ với Preview và trình duyệt.
- **Pixel:** 100% = 1 pixel ảnh ứng với 1 pixel thật của tấm nền. Ảnh 1200×800 hiển thị 600×400pt trên màn Retina vẽ đúng độ phân giải gốc (5K ở "trông như 2560×1440", MacBook để mặc định), nét từng pixel. Màn đặt độ phân giải co giãn thì macOS vẽ ra bộ đệm rồi co xuống tấm nền: màn 4K ở "trông như 2560×1440" vẽ 5120×2880 rồi co về 3840×2160, mỗi pixel bộ đệm chỉ bằng 0,75 pixel thật. Khi đó 100% Pixel là 4/3 pixel bộ đệm mỗi pixel ảnh (ảnh 1200×800 chiếm 800×533pt) để đúng cỡ 1:1 với tấm nền; ảnh vẫn hơi mềm vì đi qua lần co của macOS, muốn nét từng pixel phải đặt màn ở chế độ gốc. Cỡ tấm nền lấy từ chế độ hiển thị gốc của màn; không biết thì coi pixel bộ đệm là pixel thật. Đổi "trông như" hay kéo cửa sổ sang màn khác thì tính lại.
- **Vẽ khớp lưới pixel:** khi mỗi pixel ảnh ứng đúng với số nguyên pixel bộ đệm (100% Pixel trên màn vẽ ở độ phân giải gốc, 100% Point trên Retina, hay 200%, 300% của chúng), ảnh được đặt khớp lưới pixel và lấy mẫu điểm gần nhất: 1:1 ra đúng từng pixel, 2× ra khối 2×2 sắc cạnh. Tỉ lệ khác vẫn nội suy mượt. Không áp cho SVG. Trên màn đặt độ phân giải co giãn, macOS còn co cả màn hình xuống tấm nền sau khi app vẽ: không khớp được từng pixel thật, app không vượt qua được.
- Ảnh hưởng tới: phím `0`, chạm đúp, kích thước cửa sổ khi ảnh nhỏ hơn màn hình, con số % trên status bar.
- Đổi trong Settings có hiệu lực ngay với ảnh đang xem.

## 4. Hiệu ứng chuyển ảnh (kiểu LilyView)

Mô tả theo trí nhớ của người dùng về LilyView; sẽ tinh chỉnh ở mốc M4 khi thử tay.

- Sang ảnh **kế tiếp**: ảnh cũ trượt sang **trái** màn hình và mờ dần; ảnh mới xuất hiện từ phía **phải**, rõ dần cho tới khi vào đúng vị trí. Lùi thì ngược lại.
- Chuyển động diễn ra trên **cả màn hình**, không bị cắt bởi khung cửa sổ (kỹ thuật: lớp phủ trong suốt toàn màn hình, TECH_SPEC mục 6). Ở chế độ cửa sổ, ảnh trên lớp phủ được bo góc bằng góc cửa sổ (17pt trên macOS 26+, ~10pt trước đó) để lúc trao lại cho cửa sổ không đổi từ góc vuông sang góc bo.
- Quãng trượt: 35% chiều rộng màn hình. Alpha ảnh cũ 1 → 0, ảnh mới 0 → 1. Ảnh mới đổi kích thước dần từ khung của ảnh cũ sang khung fit của nó.
- **Bằng trackpad:** ảnh bám theo ngón tay (tiến độ = quãng vuốt / 35% chiều rộng). Thả tay khi quá 30% hoặc vuốt nhanh → hoàn tất (ease-out, tối đa 160ms); chưa tới → bật ngược về. Vuốt tiếp ngay khi hiệu ứng trước chưa xong thì hiệu ứng trước nhảy tới đích và hiệu ứng mới bắt đầu.
- **Bằng phím:** chạy tự động 160ms ease-out (chỉnh trong Settings: 0–300ms). **Giữ phím** (từ lần lặp thứ hai) → không hiệu ứng, đổi ảnh tức thì để lướt nhanh.
- Settings → *Hiệu ứng chuyển ảnh*: Trượt + mờ (mặc định) / Chỉ mờ / Không.
- Tôn trọng "Giảm chuyển động" của hệ thống: tự chuyển sang "Chỉ mờ".
- Đánh đổi có chủ ý: vì ảnh bám theo ngón tay, mỗi lần vuốt chỉ chuyển 1 ảnh. Lướt nhanh nhiều ảnh thì giữ phím ←/→ hoặc dùng filmstrip. Xem lại ở mốc M4 khi thử tay.
- Phương án lùi nếu bản thử ở M0.5 cho thấy hiệu ứng toàn màn hình bị chớp: cùng hiệu ứng nhưng diễn ra trong khung cửa sổ.

## 5. Trackpad và chuột

| Cử chỉ | Đang fit | Đang zoom |
|---|---|---|
| Vuốt 2 ngón ngang | Chuyển ảnh, ảnh bám theo ngón tay (mục 4) | Pan |
| Vuốt 2 ngón dọc | Lên: hiện filmstrip · Xuống: ẩn filmstrip | Pan |
| Pinch | Zoom quanh con trỏ; thu nhỏ quá mức fit rồi thả → vào Gallery | Zoom quanh con trỏ |
| Xoay 2 ngón | Xoay theo tay; thả ra bắt dính bội số 90° | như bên |
| Chạm đúp 2 ngón / double-click | Fit ↔ 100% tại con trỏ | như bên |
| Vuốt 3 ngón ngang | Chuyển ảnh (nếu hệ thống bật) | như bên |
| Click | Ghim/bỏ ghim status bar (nếu bật trong Settings, mặc định tắt) | như bên |
| Kéo chuột | Di chuyển cửa sổ | Pan |
| Lăn chuột (chuột có con lăn) | Không làm gì (không có gì để cuộn) | Cuộn ảnh (pan) dọc; ⇧ hoặc lăn ngang để cuộn ngang |
| Giữ ⌘ (hoặc ⌃) + lăn chuột / cuộn 2 ngón | Zoom quanh con trỏ, mỗi nấc ×1.1 | như bên |
| Chuột phải (hoặc Control-click) | Menu hệ thống (kính lỏng trên macOS 26+), phím tắt hiện ở bên phải từng mục: Mở bằng ▸ (app mặc định đầu tiên, các app mở được loại file này, "Ứng dụng khác…"), Hiện trong Finder, Chia sẻ ▸ · Sao chép ảnh, Sao chép đường dẫn · Phóng to, Thu nhỏ, Kích thước thật, Vừa cửa sổ, Xoay trái/phải (Phát/tạm dừng nếu là ảnh động) · Thông tin, Dải ảnh, Lưới ảnh, Toàn màn hình (✓ khi đang bật), Theo kích thước ảnh (✓, chỉ ở chế độ cửa sổ), Bỏ lọc (chỉ khi đang lọc) · Chuyển vào Thùng rác · Phím tắt | như bên |

Khoá trục cuộn theo 8pt đầu tiên của mỗi cử chỉ. Vuốt ngang trong pha quán tính bị bỏ qua.

## 6. Bàn phím

| Phím | Chức năng |
|---|---|
| ← → · Space, ⇧Space · PageUp, PageDown | Ảnh trước / sau (giữ để lướt nhanh) |
| Home / End | Ảnh đầu / cuối thư mục |
| + − (hoặc ⌘+ ⌘−) | Zoom to / nhỏ quanh tâm, mỗi bước nhân/chia theo "Bước thu phóng bằng phím" ở Settings (×1.1 / ×1.25 / ×1.5 / ×2, mặc định ×1.25). Bước nào nhảy qua Fit, 50%, 100%, 200%, 100% của chế độ kia (§3: đang Point thì 100% Pixel, đang Pixel thì 100% Point; màn 4K ở "trông như 2560×1440" là 67% Point và 150% Pixel, màn 5K là 50% và 200%), mức nhỏ nhất hoặc lớn nhất, hay rơi gần một mức đó (trong 1/3 bước, tối đa 5%: ×1.25 từ 64% ra 51,2% thì về 50%, không 51% rồi 50%), thì dừng ở mức đó, nên luôn tới được các mức này mà không có bước nhỏ xíu. Đang ở gần một mức (pinch dừng ở 50,5%) thì coi như đã tới, bước tiếp đi đủ một bước. 50%, 100% hoặc 200% nằm gần Fit hay gần 100% của chế độ kia thì nhường cho mức đó; 100% của chế độ kia gần Fit thì nhường cho Fit. Fit ở đây là mức `\` cho ra: khi cửa sổ co giãn theo ảnh, tính theo cửa sổ `\` sẽ dựng chứ không theo cửa sổ hiện tại (cửa sổ đã co theo zoom tới cỡ tối thiểu 320×240 làm Fit trôi theo từng bước, ra các dãy như 13 → 20 → 38 → 78). Nhỏ nhất min(Fit, 100%) / 4, lớn nhất 3200%. ↑ ↓ không zoom: chúng chỉ pan khi đang zoom (trước đây ↑ ↓ zoom khi ảnh vừa cửa sổ rồi lại pan khi đã zoom, dễ nhầm) |
| `0` | 100% (theo chế độ Point/Pixel) |
| `\` | Fit |
| Mũi tên khi đang zoom | Pan; khi đó dùng ⌘← / ⌘→ để chuyển ảnh |
| `[` / `]` | Xoay trái / phải 90° |
| F | Fullscreen |
| T | Hiện/ẩn filmstrip |
| G hoặc Enter | Vào/ra Gallery |
| I | Hiện/ẩn panel thông tin |
| E | Bật/tắt kéo giãn tương phản (ảnh 16-bit/float) |
| `,` `.` | Ảnh động: lùi/tiến 1 khung; Space tạm dừng/phát khi là ảnh động |
| ⌘O · ⌘W · ⌘Q · ⌘, | Mở · Đóng · Thoát · Settings |
| Q | Thoát app (như ⌘Q), cả trong Gallery |
| `/` · ⌘F | Lọc theo tên: mở Gallery với ô lọc (mục 8.1), sẵn chữ đang lọc nếu có |
| ⌘⇧F | Bỏ lọc: về cả thư mục, giữ nguyên ảnh đang xem |
| ⌘C · ⌘⇧C | Sao chép ảnh · Sao chép đường dẫn |
| ⌘⇧R | Hiện trong Finder |
| ⌘⌫ | Chuyển vào Thùng rác (hỏi xác nhận, tắt được trong Settings), rồi sang ảnh kế |
| Esc | Thoát Gallery → thoát fullscreen → đóng cửa sổ. Esc không đóng panel thông tin (đóng bằng I hoặc ⌘I; panel đi theo cửa sổ khi cửa sổ đóng): trước đây Esc đóng panel trước, thêm một lần bấm mới thoát được. Esc bấm lúc cửa sổ đang vào/ra toàn màn hình hoặc Gallery đang phóng/thu không mất: nó chạy ngay khi hoạt ảnh xong. Esc, ⌘W và ⌘M không phụ thuộc nút đèn giao thông: các nút này mờ đi cùng thanh tiêu đề khi rê chuột ra ngoài, và hệ thống tắt nút đã mờ hẳn, nên trước đây Esc, ⌘W, ⌘M không làm gì khi thanh tiêu đề đang ẩn |
| `?` · ⌘/ | Bảng phím tắt (mục 6.1) |

Không có phím `1`, `2`, `R`. Bảng phím nằm ở một nơi (`KeyBindings.swift`) và mọi lệnh cũng có trong menu chính. Tên lệnh và phím tắt hiển thị của menu chính và menu chuột phải lấy từ một bảng (`MenuCommand`); phím tắt hiện ở cột bên phải, không viết trong ngoặc ở tên. Phím không kèm ⌘/⌃/⌥ (`[` `]` `T` `G` Home End…) chỉ để hiển thị trong menu, phím thật vẫn do `KeyBindings` xử lý (để không cướp chữ gõ vào ô lọc của Gallery). Mục menu làm mờ khi lệnh không làm gì lúc đó (không có ảnh, không phải ảnh động, không phải TIFF kéo giãn được) và có dấu ✓ cho các lệnh bật/tắt đang bật (Thông tin, Dải ảnh, Lưới ảnh, Toàn màn hình, Theo kích thước ảnh, Kéo giãn, Phát). Menu Xem có thêm Kéo giãn tương phản (E), Phát/tạm dừng, Khung trước/sau.

Bố cục bàn phím không phải chữ Latin (Nga, Hàn, Nhật kana…): phím chữ đọc theo bố cục Latin của người dùng ở cùng vị trí phím, như macOS làm với phím ⌘ (phím F gõ ra "а" trên bàn phím Nga vẫn là toàn màn hình). Ô lọc của Gallery vẫn nhận ký tự thật để tìm tên file bằng mọi chữ viết.

### 6.1 Bảng phím tắt

Một chức năng thường có nhiều phím (Ảnh sau: → · Space · Page Down · ⌘→ · vuốt 2 ngón), mà menu macOS chỉ hiện được một phím mỗi mục. Bảng phím tắt liệt kê đủ:

- Mở bằng `?`, ⌘/ (menu Trợ giúp → Phím tắt), mục "Phím tắt" cuối menu chuột phải, hoặc nút "Xem phím tắt…" ở tab Điều khiển của Settings. Đóng bằng Esc, `?`, ⌘/ hoặc click ra ngoài.
- Panel làm mờ (lớp làm mờ `.behindWindow` `.hudWindow` như info panel, cùng Độ tối với các thanh, thêm lớp tối 40% cho dễ đọc): cửa sổ **đục**, thanh tiêu đề ẩn và trong suốt, bo góc và bóng theo hệ thống (cùng lý do như info panel §9: kính trong cửa sổ đục thành đen đặc, cửa sổ không đục có bóng tốn GPU của WindowServer), nằm giữa cửa sổ xem ảnh và đi theo nó (cửa sổ con, cả khi fullscreen). Màn hình nhỏ thì cuộn được.
- Hai cột, theo nhóm: Chuyển ảnh · Thu phóng và di chuyển · Xoay và hiển thị · Ảnh động | Cửa sổ · Tệp · Lưới ảnh. Mỗi dòng: tên lệnh (lấy từ `MenuCommand`, giống menu) bên trái; bên phải là các phím dạng nút phím, rồi cử chỉ (chữ mờ, có biểu tượng bàn tay). Phím chỉ dùng được trong một tình huống có ghi chú nhỏ bên cạnh: "khi chưa phóng to", "khi đang phóng to", "ảnh tĩnh", "ảnh động"; cả dòng cùng một ghi chú thì ghi một lần dưới tên lệnh.
- Phím của chế độ xem ảnh không viết tay: bảng hỏi `KeyBindings` với từng phím và tổ hợp ⇧/⌘ ở ba tình huống (ảnh tĩnh chưa zoom, đang zoom, ảnh động), rồi thêm phím ⌘ của menu. Tổ hợp làm đúng như phím gốc (⇧→ = →) không được liệt kê. Đổi phím trong `KeyBindings` thì bảng tự đổi theo. Phần Gallery và cử chỉ (mục 5, 8) ghi tay, cùng dòng "Theo kích thước ảnh: `\` (bấm hai lần)" ở nhóm Cửa sổ (§2: nhấn đúp không phải một phím trong `KeyBindings`, trước đây vì thế mà không có trong bảng).

## 7. Dải ảnh — filmstrip (hàng ảnh thu nhỏ sát đáy màn hình)

```
 màn hình
┌──────────────────────────────────────────────────────────────────────────┐
│                                                                          │
│                    ┌───────────────────────┐                             │
│                    │   cửa sổ ảnh chính    │                             │
│                    └───────────────────────┘                             │
│                                                                          │
│┌────────────────────────────────────────────────────────────────────────┐│
││ ▢ ▢ ▢ ▢ ▢ ▢ ▢ ▢ ▢ ▢ ▢ ▣ ▢ ▢ ▢ ▢ ▢ ▢ ▢ ▢ ▢ ▢ ▢ ▢   ← filmstrip, 1 hàng  ││
│└────────────────────────────────────────────────────────────────────────┘│
│                              (Dock)                                      │
└──────────────────────────────────────────────────────────────────────────┘
```

- Một **panel riêng** (`NSPanel` không viền, không nhận focus, nổi trên cửa sổ thường), **nằm ngoài cửa sổ chính**, đặt sát đáy `visibleFrame` của màn hình đang chứa cửa sổ chính (ngay trên Dock nếu Dock hiện), rộng **toàn bộ chiều ngang màn hình**.
- Một hàng duy nhất. Chiều cao thumbnail theo Settings: Nhỏ 48 / Vừa 72 (mặc định) / Lớn 104pt; panel cao hơn thumbnail 16pt. Thumbnail rộng theo tỉ lệ ảnh (kẹp 0.5–2.5 lần chiều cao), cách nhau 4pt, bo góc 4pt. Nền kính mờ tối.
- Ảnh hiện tại nằm **giữa** hàng, có vòng màu nhấn của hệ thống (accent) dày 3pt (như vòng chọn của Gallery) nằm ngoài ảnh 2,5pt (trên nền tối nên thấy rõ cả với ảnh trắng); hàng trượt mượt (120ms) khi chuyển ảnh; đầu và cuối thư mục thì hàng dừng lại, chừa 8pt trước ảnh đầu và sau ảnh cuối để vòng chọn không bị mép màn hình cắt.
- Tương tác: click thumbnail → nhảy tới ảnh đó; cuộn 2 ngón (ngang hoặc dọc) trên hàng → lướt hàng mà chưa đổi ảnh; rê chuột → tooltip tên file; chuột phải → chuyển tới ảnh đó rồi hiện cùng menu với ảnh.
- **Hiện/ẩn** (Settings → Dải ảnh):
  - *Tự ẩn* (mặc định): hiện khi nhấn `T`, vuốt 2 ngón lên, hoặc đưa chuột xuống sát đáy màn hình; tự trượt xuống ẩn sau 2s chuột rời panel.
  - *Luôn hiện*: panel cố định; vùng khả dụng của cửa sổ chính trừ đi chiều cao panel.
  - `T` luôn bật/tắt trạng thái ghim.
- Khi filmstrip hiện, cửa sổ chính bị đẩy lên nếu đang chồng lên panel (không bao giờ che nhau).
- Fullscreen: filmstrip đang bật (`T`, vuốt lên, hoặc chế độ *Luôn hiện*) chiếm phần đáy màn hình, ảnh fit trong phần còn lại, không bị đè; status bar nằm ngay trên filmstrip. Lúc chỉ ló ra vì chuột chạm đáy màn hình (tự ẩn) thì vẫn phủ lên ảnh để ảnh không nhảy.
- Thumbnail chỉ nằm trong RAM; ô chưa có thumbnail hiện nền xám, ô chưa biết tỉ lệ coi là 1:1.
- Ẩn cùng app (khi app không còn ở trước, panel cũng ẩn).
- Vùng nóng "đưa chuột xuống sát đáy màn hình" nằm cùng chỗ với vùng tự hiện của Dock. Quy tắc: nếu Dock ở đáy và đang tự ẩn, vùng nóng của filmstrip là dải 4pt ngay trên mép đáy và chỉ kích hoạt khi cửa sổ ViVuView đang ở trước. Hành vi này được thử ở M0.5; nếu không ổn định thì bỏ vùng nóng, filmstrip chỉ hiện bằng `T` hoặc vuốt 2 ngón lên.

## 8. Lưới ảnh — gallery (masonry)

```
┌────────────────────────────────────────────────────────────────────┐
│ ● ● ●   ~/Photos/DaLat-2026 · 384 ảnh · IMG_0421.CR3      [− cỡ +] │
│ ┌─────┐ ┌─────┐ ┌─────┐ ┌─────┐ ┌─────┐ ┌─────┐                     │
│ │     │ │     │ │     │ │     │ │     │ │     │  mọi cột cùng       │
│ │     │ └─────┘ │     │ └─────┘ │     │ │     │  chiều ngang        │
│ └─────┘ ┌─────┐ │     │ ┌─────┐ └─────┘ │     │                     │
│ ┌─────┐ │     │ └─────┘ │▓▓▓▓▓│ ┌─────┐ └─────┘  chiều dọc theo     │
│ │     │ │     │ ┌─────┐ │▓▓▓▓▓│ │     │ ┌─────┐  tỉ lệ ảnh          │
│ └─────┘ └─────┘ │     │ └─────┘ │     │ │     │  ▓ = đang chọn      │
└────────────────────────────────────────────────────────────────────┘
```

- **Cửa sổ tự phóng to:** vào Gallery, cửa sổ mở ra toàn bộ vùng khả dụng của màn hình (không phải fullscreen hệ thống); frame cũ được ghi nhớ. *Đã làm (M6):* cửa sổ đổi cỡ tức thì, còn chuyển động nằm ở nội dung (ảnh bay từ đúng vị trí cũ trên màn hình về ô của nó, các ô hiện dần) — animate khung cửa sổ cùng lúc với Metal làm hình bị co giãn trong lúc đổi cỡ. Chọn ảnh để thoát → cửa sổ thu về khung fit của ảnh được chọn, tâm tại tâm cũ. Đang fullscreen thì giữ fullscreen. Filmstrip ẩn trong lúc ở Gallery.
- **Bố cục:** **số cột** theo Settings (mặc định 5, 2–10), khe 6pt, lề 12pt. `rộng cột = (W − 2·lề − (số cột − 1)·khe) / số cột`: các cột chia đều bề ngang nên mọi ô **cùng chiều ngang**, cửa sổ rộng ra thì ô to lên, số cột giữ nguyên. (Trước đây Settings đặt độ rộng cột mục tiêu bằng pt, nhưng cột thực luôn bị kéo giãn để lấp kín bề ngang nên con số pt không bao giờ đúng; số cột thì người dùng thấy đúng như đặt.) Mỗi ảnh theo thứ tự thư mục vào **cột đang thấp nhất** (hoà thì cột trái hơn). Chiều cao ô = rộng cột × (cao/rộng của ảnh), kẹp trong [0,2; 5,0] × rộng cột (ảnh từ 5:1 tới 1:5 hiện trọn; trước đây [0,3; 3,0] cắt mất hai bên các logo, banner ngang 4–5:1); ảnh vượt giới hạn thì cắt giữa.
- **Khi kích thước ảnh chưa đọc xong:** thư mục ≤ 2.000 ảnh thì chờ đủ rồi mới hiện lưới (thường dưới 0,5s; quá 300ms thì hiện lưới giữ chỗ trước). Thư mục lớn hơn: phần đầu đã biết kích thước được xếp chính thức, phần còn lại là ô giữ chỗ tỉ lệ 3:2 màu xám, kèm vạch tiến độ mảnh ở thanh trên. Ô đã xếp chính thức **không bao giờ nhảy cột**; khi ô giữ chỗ được thay bằng ô thật, ô đang chọn được giữ đứng yên trên màn hình.
- Ảnh bo góc 8pt (`Tuning.galleryCornerRadius`); ô đang chọn có vòng màu nhấn (accent) dày 3pt nằm ngoài ô 3pt, bao cả ảnh lẫn tên file, bo góc theo ảnh. Vòng chọn là **dấu duy nhất** trên lưới: rê chuột không vẽ gì (trước đây ô đang rê có viền xám mảnh, cùng lúc với vòng xanh trông như hai mức chọn, và đứng lại ở ô cũ khi dùng phím). Thanh trên hiện đường dẫn thư mục, số ảnh, tên file của ô đang chọn, và hai nút bớt/thêm cột (⊖ ⊕, biểu tượng tròn 15pt như các nút ở thanh tiêu đề).
- Thanh trên giống thanh tiêu đề cửa sổ xem ảnh (mục 2.2): cùng chiều cao, nền kính, chữ 13pt đậm canh giữa, nút bên phải, cùng quầng tối quanh chữ (thumbnail cuộn dưới thanh); nút đèn giao thông luôn hiện trong Gallery; kéo để dời cửa sổ, nhấn đúp để phóng to cửa sổ.
- **Chuyển cảnh:** vào — ảnh đang xem thu nhỏ (220ms, ease-out) về đúng ô của nó, các ô khác hiện dần; chọn — ô phóng to thành chế độ xem.
- **Tên file dưới ảnh** (kiểu Google Images): mỗi ô có một dòng tên ngay dưới ảnh, chữ 13pt **căn giữa** cột, **màu trắng** (trên nền Xám nhạt là chữ tối; bản đầu dùng chữ xám 11pt canh trái, khó đọc), tên dài thì cắt ở giữa để còn số thứ tự và đuôi file (`IMG_20260…0421.CR3`), chừa 4pt mỗi bên. Ô cao thêm 24pt cố định (`Tuning.galleryCaptionHeight`), tên là một phần của ô: vòng chọn bao cả ảnh lẫn tên, bấm vào tên cũng là bấm vào ô. Cột hẹp hơn 140pt (`Tuning.galleryCaptionMinColumnWidth`) thì không hiện tên (chỉ vừa vài chữ). Tắt được trong Settings → Hiển thị → "Hiện tên file trong lưới ảnh" (mặc định bật). Tên vẽ bằng Core Text thành texture nhỏ, chỉ cho các ô đang thấy, giữ trong RAM.
- **Điều khiển:** cuộn 2 ngón dọc; ←/→ = ô trước/sau theo thứ tự thư mục; ↑/↓ = ô gần nhất phía trên/dưới trong cùng cột; PageUp/PageDown; Home/End; `/` hoặc ⌘F = lọc theo tên (mục 8.1); pinch, + − hoặc ⌘+/⌘− bớt/thêm một cột (pinch: mỗi nấc phóng 0,2 là một cột, `Tuning.galleryPinchStep`); Enter/Space/G/click trên ô = mở (G ở cửa sổ xem ảnh mở Gallery tại ảnh hiện tại, G trong Gallery mở ô đang chọn: G đi qua lại giữa ảnh và ô của nó; trước đây G trong Gallery quay lại ảnh lúc mở như Esc, không tiện khi đã chọn ô khác; không có ô nào vì bộ lọc không khớp thì G quay lại như Esc), pinch-out tiếp khi đã ở số cột ít nhất cũng mở ô dưới ngón tay; I hoặc ⌘I = panel thông tin (mục 9); Esc = quay lại ảnh trước đó (kể cả khi panel thông tin đang hiện); F = toàn màn hình; Q = thoát app; `?` = bảng phím tắt. Phím chữ luôn là lệnh như ở cửa sổ xem ảnh; tìm theo tên dùng bộ lọc, và khi ô lọc đang hiện thì mọi chữ (kể cả G, F, Q) vào ô lọc. Trước đây có thêm gõ chữ để nhảy tới file có tên bắt đầu bằng chuỗi gõ; nó làm cùng việc với bộ lọc nhưng kém hơn (chỉ khớp đầu tên, không thấy mình đã gõ gì) và tranh phím với lệnh, phải dùng luật "chữ cách chữ trước dưới 1 giây là phần của tên" mà người dùng không thấy, phím I cũng bị giữ cho gõ tên, nên đã bỏ.

### 8.1 Lọc theo tên
- **Mở ô lọc:** `/` hoặc ⌘F (cả từ chế độ xem ảnh: mở Gallery rồi mở ô lọc), nút kính lúp cạnh ⊖ ⊕ trên thanh Gallery, hoặc bấm chip lọc trên thanh tiêu đề (mục 2.2).
- **Hình thức:** ô nhập dạng viên thuốc kiểu Spotlight, nền kính như các thanh, nổi giữa phía trên lưới ngay dưới thanh Gallery, rộng tối đa 520pt: kính lúp, chữ gõ (15pt, gợi ý "Lọc theo tên"), số ảnh khớp `12/384`, nút ✕ xoá chữ. Lưới dịch xuống 48pt để ô lọc không che hàng đầu. Là ô nhập thật nên gõ tiếng Việt (Telex, VNI) và các bộ gõ khác được; ⌘A ⌘C ⌘X ⌘V dùng trong ô (app không có menu Sửa).
- **Cách khớp:** mọi từ gõ (cách nhau bằng dấu cách) phải có trong tên file, không phân biệt hoa thường và **không phân biệt dấu** (`da lat` khớp `Đà Lạt.jpg`, đ coi như d); gõ `.png` là lọc theo đuôi file.
- **Lưới đổi ngay khi gõ:** chỉ còn ảnh khớp, xếp lại bằng masonry. Ảnh đang chọn giữ nguyên nếu còn khớp, không thì ảnh lúc mở Gallery, không nữa thì ảnh khớp đầu tiên. Không ảnh nào khớp: giữa lưới hiện "Không có ảnh nào khớp “…”".
- **Phím khi ô lọc hiện:** chữ và dấu cách vào ô lọc (cả khi bấm vào lưới làm ô mất focus: gõ tiếp là ô nhận lại), ⌫ xoá chữ; ← → ↑ ↓, PageUp/PageDown, Home/End vẫn di chuyển trong lưới; Enter mở ảnh đang chọn; Esc lần đầu xoá chữ, lần hai đóng ô lọc, lần ba mới rời Gallery. F, G, Q, + − là chữ khi ô lọc hiện (dùng ⌃⌘F, ⌘+ ⌘− nếu cần).
- **Mở ảnh từ kết quả lọc:** chế độ xem ảnh duyệt trong các ảnh khớp như một album tạm: ←/→, Home/End, filmstrip và vị trí `3/12` chỉ tính ảnh khớp; status bar có `Lọc: “…”`, thanh tiêu đề có chip lọc. Quay lại Gallery (G, `/`) thì bộ lọc vẫn ở trong ô. Esc/G rời Gallery khi chữ lọc còn đó thì bộ lọc vẫn áp dụng; nếu ảnh lúc mở Gallery không khớp thì mở ảnh đang chọn.
- **Bỏ lọc:** ⌘⇧F, ✕ trên chip, menu Xem → Bỏ lọc hoặc menu chuột phải → Bỏ lọc. Về cả thư mục, ảnh đang xem giữ nguyên, vị trí tính lại theo cả thư mục (`3/12` → `57/384`), filmstrip hiện đủ ảnh. Esc ở chế độ xem ảnh không bỏ lọc (Esc vẫn là thoát toàn màn hình / đóng cửa sổ).
- **Tự bỏ lọc:** mở file hay thư mục khác (Mở…, kéo thả, Finder); hết file khớp (đổi tên, xoá, chuyển ảnh khớp cuối cùng vào Thùng rác). File thêm/bớt trong thư mục mà vẫn còn file khớp thì bộ lọc áp lại cho danh sách mới.

## 9. Panel thông tin (phím I, kiểu Pixea)

```
┌──────────────────────────────┬───────────────────────┐
│                              │ ▁▂▅▇▅▃▂▁  histogram   │
│                              │ ───────────────────── │
│            ẢNH               │ Chung                 │
│                              │  Tên      IMG_0421.CR3│
│                              │  Loại     Canon RAW   │
│                              │  Kích thước 6000×4000 │
│                              │  Dung lượng 24,5 MB   │
│                              │  …                    │
│                              │ Máy ảnh               │
│                              │  ƒ/2.8 · 1/250s · ISO…│
│                              │ Vị trí   [bản đồ nhỏ] │
└──────────────────────────────┴───────────────────────┘
   cửa sổ ảnh (không đổi)         panel 280pt, gắn bên phải
```

- Panel rộng 280pt, **gắn vào cạnh phải cửa sổ ảnh** như một cửa sổ con (đi theo khi cửa sổ di chuyển/đổi cỡ), cao bằng cửa sổ ảnh (tối thiểu 360pt), không che ảnh.
  - Khi panel mở, cửa sổ tự co theo ảnh chừa sẵn 288pt bên phải màn hình (280pt + khe 8pt, tối đa 1/3 bề ngang màn hình), kể cả khi phóng to làm cửa sổ lớn dần; bật/tắt panel thì cửa sổ co lại hoặc lấy lại chỗ đó. Mức zoom giữ nguyên (kể cả khi đang thu nhỏ dưới mức vừa màn hình); chỉ cửa sổ đang vừa ảnh mà bị màn hình giới hạn mới được vừa lại theo chỗ mới. Nhờ vậy ảnh lớn hay phóng to không đẩy panel sang bên kia màn hình. Mở ảnh khi panel đang mở (kể cả lúc khởi động) thì riêng cửa sổ chính nằm giữa màn hình, panel ở bên phải nó; chỉ cửa sổ quá rộng, không còn chỗ cho panel bên phải, mới dịch sang trái vừa đủ.
  - Cửa sổ người dùng tự kéo giãn (khung cố định) không bị đổi cỡ: bên phải không đủ chỗ mà bên trái đủ thì panel gắn bên trái (cửa sổ bị kéo sát mép phải); hai bên đều không đủ thì panel phủ lên mép phải cửa sổ, sát mép phải màn hình, không nhảy sang trái.
  - Ở fullscreen: phủ lên mép phải.
  - **Gallery:** vào Gallery thì panel ẩn; I hoặc ⌘I hiện nó phủ lên mép phải lưới. Bật/tắt trong Gallery không đổi trạng thái đã nhớ của cửa sổ xem ảnh: rời Gallery thì panel trở lại như trước khi vào.
- Nền kính mờ, cuộn dọc khi nội dung dài. Nội dung đổi ngay khi chuyển ảnh.
- Cửa sổ con là `NSPanel` có thanh tiêu đề ẩn và trong suốt (`.titled, .fullSizeContentView`, không nút, không kéo được), **đục** như cửa sổ ảnh: bo góc và bóng theo hệ thống. Nền là lớp làm mờ `.behindWindow` (`.hudWindow`, cùng lớp tối theo Độ tối của các thanh) thay vì Kính lỏng, kể cả trên macOS 26+: kính chỉ lấy nội dung trong chính cửa sổ của nó nên trong cửa sổ đục thành đen đặc, còn cửa sổ không đục có bóng khiến WindowServer tính lại bóng liên tục (BENCH.md). Ở fullscreen và Gallery, panel phủ trong cửa sổ ảnh vẫn dùng kính.
- Các nhóm (nhóm trống thì ẩn):
  1. **Histogram** RGB chồng nhau + luma, cao 80pt.
  2. **Chung:** tên, thư mục (click → hiện trong Finder), loại, kích thước pixel + megapixel, dung lượng, DPI, độ sâu bit, profile màu, ngày chụp, ngày sửa.
  3. **Máy ảnh:** hãng/model, ống kính, tiêu cự, khẩu độ, tốc độ, ISO, bù phơi sáng, flash, cân bằng trắng.
  4. **Vị trí:** bản đồ nhỏ 160pt + toạ độ (click → mở Maps). Chỉ khi ảnh có GPS.
  5. **Hiển thị:** mức zoom, độ phân giải đang hiển thị (với ảnh khổng lồ: level và trạng thái nạp), số khung (ảnh động).
- Mọi giá trị chọn và copy được: nhấp vào giá trị thì panel nhận bàn phím, ⌘C chép chữ đang chọn (không phải ảnh), ⌘A chọn cả giá trị; phím khác trả bàn phím về cửa sổ xem ảnh. `I` hoặc ⌘I để đóng, Esc không đóng panel (mục 6); trạng thái mở/đóng được nhớ.

## 10. Cửa sổ cấu hình (⌘,)

Cửa sổ Settings kiểu chuẩn của macOS: `NSTabViewController` kiểu `.toolbar` (hàng biểu tượng trên thanh công cụ, `toolbarStyle = .preference`), mỗi tab là một SwiftUI `Form` kiểu grouped (các nhóm bo góc như System Settings), công tắc dạng switch. 5 tab (Chung, Hiển thị, Điều khiển, Định dạng, Hiệu năng), rộng 520pt; cửa sổ cao đúng bằng nội dung của tab (đo chiều cao tài liệu của `Form`, không gán số cố định: chữ dịch dài hay hàng hiện/ẩn như chú thích, hai thanh trượt của Kính mờ đều làm tab cao/thấp theo), không quá màn hình; riêng tab Định dạng (danh sách dài) cao tối đa 560pt rồi cuộn, thanh cuộn luôn hiện (kiểu `.legacy` cho riêng tab này; thanh cuộn nổi tự ẩn làm hàng cuối bị cắt trông như hết nội dung, còn `.scrollIndicators(.visible)` trên macOS vẫn tự ẩn theo kiểu nổi); giữ mép trên, chỉ đẩy lên khi mép dưới sẽ ra ngoài màn hình; đổi tab chỉ chạy một hiệu ứng đổi cỡ (sau khi tab mới đã vào chỗ; trong lúc chuyển, form tạm được dàn theo cỡ tab cũ và AppKit trả khung cửa sổ lại, chỉnh theo lúc đó chỉ thêm hiệu ứng thừa), và chỉ chỉnh lại khi chiều cao form thật sự đổi; tiêu đề cửa sổ là tên tab. Mọi thay đổi có hiệu lực ngay, không có nút Lưu. Chỉ gồm các tham số cần thiết:

```
┌───────────────────────────────────────────────────────┐
│  Chung   Hiển thị   Điều khiển   Định dạng   Hiệu năng │
├───────────────────────────────────────────────────────┤
│ Kích thước 100%          (•) Point   ( ) Pixel        │
│ Khi mở ảnh               [Vừa màn hình, tối đa 100% ▾]│
│ Nền (cho ảnh trong suốt) [Ô caro ▾]                   │
│ Thanh tiêu đề            [Khi rê chuột ▾]             │
│ Thanh trạng thái         [Khi rê chuột ▾]             │
│ Hiệu ứng chuyển ảnh      [Trượt + mờ ▾]               │
│ Thời lượng hiệu ứng      ──●────── 160 ms             │
│ ───────────────────────────────────────────────────── │
│ Dải ảnh                  [Tự ẩn ▾]                    │
│ Cỡ ảnh thu nhỏ trong dải ảnh  [Vừa ▾]                 │
│ Số cột lưới ảnh          ───●───── 5                  │
└───────────────────────────────────────────────────────┘
```

| Tab | Tham số | Giá trị (mặc định in đậm) |
|---|---|---|
| **Chung** | Ngôn ngữ | **Theo hệ thống** / từng ngôn ngữ ở mục 12 (tên viết bằng chính ngôn ngữ đó); có hiệu lực khi mở lại app |
| | Sắp xếp từng thư mục như Finder đang hiện | **Bật** / Tắt. Bật: mỗi thư mục theo cách sắp xếp đặt trong Tùy chọn xem của Finder (⌘J) cho thư mục đó (TECH_SPEC §5.1): danh sách theo cột đang sắp xếp và chiều của cột; biểu tượng, bộ sưu tập, cột theo "Sắp xếp theo" (tên, loại A→Z; ngày mới nhất trước; dung lượng lớn nhất trước); nhóm theo loại hoặc ngày (Today, Yesterday…) thì theo nhóm, trong nhóm theo cách sắp xếp. Finder không có cách sắp xếp mà ViVuView theo được (biểu tượng xếp tay, sắp theo thẻ, ngày mở gần nhất…) thì dùng hai dòng dưới. Đổi cách sắp xếp trong Finder rồi quay lại ViVuView thì danh sách theo ngay (ảnh đang xem giữ nguyên). Công tắc nằm riêng một nhóm |
| | Sắp xếp ảnh trong thư mục | **Tên** (so số như Finder: 2 trước 10) / Ngày sửa / Ngày chụp / Dung lượng; tăng/giảm. Nhóm riêng dưới công tắc trên. Khi công tắc bật, nhóm có tiêu đề "Khi Finder không có thứ tự để theo" và chú thích ví dụ (biểu tượng xếp tay, sắp theo thẻ hay ngày mở gần nhất): đây là thứ tự dự phòng. Khi tắt, không tiêu đề, không chú thích: đây là thứ tự duy nhất. (Bản đầu để ba dòng chung một nhóm, chú thích "dùng thứ tự ở trên", nhìn như hai dòng dưới vẫn có hiệu lực; mục "Tên (như Finder)" cũng dễ lẫn với công tắc nên bỏ "như Finder".) |
| | Khi tới ảnh cuối | **Dừng lại** / Quay vòng về đầu |
| | Hỏi trước khi chuyển vào Thùng rác | **Bật** / Tắt |
| | Thoát ứng dụng khi đóng cửa sổ | **Bật** / Tắt |
| **Hiển thị** | Kích thước 100% | **Point** / Pixel |
| | Khi mở ảnh | **Vừa màn hình, tối đa 100%** / Luôn vừa màn hình / Luôn 100% |
| | Nền (cho ảnh trong suốt) | Đen / Xám đậm / Xám / Xám nhạt / Kính mờ / **Ô caro** (chỉ hiện sau phần trong suốt của ảnh; ảnh không trong suốt vẫn trên nền đen). Trên nền Xám nhạt, dòng chữ giữa cửa sổ (gợi ý mở ảnh, lỗi) đổi sang chữ tối. Kính mờ (trong mã: `translucent`; lớp làm mờ kiểu cũ, có trên mọi macOS 14+, không phải Liquid Glass nên không gọi là "Kính lỏng" như kính của các thanh): các cửa sổ phía sau hiện qua một lớp làm mờ (`NSVisualEffectView` `.behindWindow`, `.hudWindow`), cửa sổ vẫn đục (cửa sổ có thanh tiêu đề mà không đục khiến WindowServer tính lại bóng liên tục, gần 100% GPU, BENCH.md); ở fullscreen không có gì phía sau cửa sổ (Space riêng) nên nền là màu đặc theo Độ sáng của nền (mặc định xám tối 25%) |
| | Độ đục của nền (chỉ hiện khi Nền = Kính mờ; tab cao thêm hai hàng) | 0–100%, **0%** — lớp xám phủ lên lớp làm mờ, alpha bằng giá trị này: 0% chỉ còn lớp làm mờ, 100% là màu đặc. Kéo là đổi ngay |
| | Độ sáng của nền (chỉ hiện khi Nền = Kính mờ) | 0–100%, **25%** — 0% lớp làm mờ tối (`.hudWindow`, giao diện tối), 100% lớp làm mờ sáng (`.fullScreenUI`, giao diện sáng); ở giữa hai lớp hoà vào nhau theo tỉ lệ (lớp sáng có alpha bằng giá trị này) nên kéo đổi liền mạch, không nhảy. Lớp xám của Độ đục có cùng độ sáng (0% đen, 100% trắng). Từ 50% trở lên dòng chữ giữa cửa sổ là chữ tối. Chỉ giữ trên màn hình lớp làm mờ đang cần (0% hay 100% chỉ một lớp; đục 100% không lớp nào) vì mỗi lớp làm mờ sau cửa sổ tốn GPU của WindowServer |
| | Thanh tiêu đề | **Khi rê chuột** / Luôn hiện (mục 2.2; chỉ ở chế độ cửa sổ) |
| | Thanh trạng thái | **Khi rê chuột** / Luôn hiện / Không bao giờ |
| | Bấm vào ảnh để ghim thanh trạng thái | Bật / **Tắt** (chỉ dùng được khi Thanh trạng thái = Khi rê chuột) |
| | Kính lỏng (thanh tiêu đề, thanh trạng thái và các thanh nổi; chỉ macOS 26+, macOS 14–15 dùng kính mờ kiểu cũ) | Mờ / **Trong** — hai biến thể Liquid Glass của Apple (`NSGlassEffectView.Style` `.regular` / `.clear`); "kính mờ" là vật liệu cũ, không phải tên của biến thể regular |
| | Độ tối của các thanh đó | 0–80%, **35%** (lớp đen dưới nội dung thanh; áp dụng ngay cho mọi thanh đang mở) |
| | Hiệu ứng chuyển ảnh | **Trượt + mờ** / Chỉ mờ / Không |
| | Thời lượng hiệu ứng | 0–300ms, **160ms** |
| | Dải ảnh | **Tự ẩn** / Luôn hiện |
| | Cỡ ảnh thu nhỏ trong dải ảnh | Nhỏ / **Vừa** / Lớn |
| | Số cột lưới ảnh | 2–10, **5** (cột chia đều bề ngang cửa sổ) |
| | Hiện tên file trong lưới ảnh | **Bật** / Tắt (mục 8; cột thực hẹp hơn 140pt thì không hiện) |
| | Đảo chiều vuốt chuyển ảnh | **Tắt** / Bật |
| | Bước thu phóng bằng phím | 1.1 / **1.25** / 1.5 / 2 |
| | Giữ mức thu phóng khi chuyển ảnh | **Tắt** (mỗi ảnh về fit) / Bật |
| **Hiệu năng** | Số ảnh nạp trước mỗi phía | 1 / **2** / 3 / 4 |
| | Bộ nhớ cho ảnh thu nhỏ | **Tự động** (1/16 RAM máy, 256 MB–2 GB; 16 GB RAM → 1 GB ≈ 20.000 ảnh) / 128 / 256 / 384 / 768 MB. Thiếu RAM thì tự giảm |
| | Bộ nhớ cho ảnh lớn (chia ô) | 256 / **512** / 1024 / 2048 MB |
| | RAW | **Dùng ảnh xem trước nhúng** / Luôn xử lý RAW đầy đủ |
| | Dòng ghi chú | "ViVuView không lưu ảnh thu nhỏ hay bộ nhớ đệm ra đĩa." |

Mọi thanh kéo có một vạch nhỏ dưới rãnh ở giá trị mặc định; kéo tới gần (trong 2% chiều dài) thì nút hít vào vạch.

Bảng phím tắt không chỉnh được trong đợt này; xem ở bảng phím tắt (mục 6.1, nút "Xem phím tắt…" ở tab Điều khiển).

### 10.1 Tab Định dạng — gắn định dạng file với ViVuView

Chọn những loại file mà bấm đúp trong Finder sẽ mở bằng ViVuView.

```
┌───────────────────────────────────────────────────────┐
│  Chung   Hiển thị   Điều khiển   Định dạng   Hiệu năng │
├───────────────────────────────────────────────────────┤
│ Mở bằng ViVuView khi bấm đúp trong Finder:            │
│                                                       │
│ Ảnh thông dụng                        [Chọn cả nhóm]  │
│  ☑ JPEG  .jpg .jpeg                                   │
│  ☑ PNG   .png                                         │
│  ☑ HEIC  .heic .heif              đang mở bằng: Preview│
│  ☐ GIF   .gif                                         │
│  ☑ WebP  .webp                                        │
│  …                                                    │
│ RAW máy ảnh                           [Chọn cả nhóm]  │
│  ☐ Canon .cr2 .cr3                                    │
│  …                                                    │
│ Chuyên dụng                           [Chọn cả nhóm]  │
│  ☑ TIFF  .tif .tiff                                   │
│  ☐ PSD/PSB .psd .psb                                  │
│                                                       │
│ [Chọn tất cả]  [Bỏ chọn tất cả]                       │
└───────────────────────────────────────────────────────┘
```

- Danh sách cuộn, chia 3 nhóm:
  - **Ảnh thông dụng:** JPEG, PNG, HEIC/HEIF, GIF, WebP, AVIF, BMP, JPEG XL, SVG, ICO/ICNS.
  - **RAW máy ảnh:** Canon (CR2, CR3), Nikon (NEF), Sony (ARW), Fujifilm (RAF), Adobe DNG, Olympus/OM (ORF), Panasonic (RW2), Pentax (PEF); thêm một dòng "RAW khác" gộp các loại còn lại mà hệ thống đọc được.
  - **Chuyên dụng:** TIFF/BigTIFF, PSD/PSB, OpenEXR, JPEG 2000, TGA.
- Mỗi dòng: tên định dạng, dòng phụ chữ mờ gồm các đuôi file và tên app hiện đang là mặc định của loại đó (ghi "ViVuView" khi đã gắn), công tắc ở bên phải.
- **Trạng thái ô chọn phản ánh hệ thống**, không phải một giá trị lưu riêng: mỗi lần mở tab, app hỏi macOS xem trình mặc định của từng loại là gì. Nếu người dùng đổi trong Finder (Get Info → Open with) thì tab này hiển thị đúng theo.
- **Tích:** đặt ViVuView làm mặc định cho loại đó, có hiệu lực ngay. macOS có thể hiện hộp thoại xác nhận của hệ thống; nếu người dùng từ chối thì ô tự bỏ tích.
- **Bỏ tích:** trả về app đã là mặc định trước khi ViVuView nhận (app được ghi nhớ lúc tích); nếu không còn app đó thì trả về Preview.
- Nút "Chọn cả nhóm", "Chọn tất cả", "Bỏ chọn tất cả" áp dụng hàng loạt; khi đó chỉ hiện một dòng tổng kết lỗi (nếu có) thay vì từng thông báo.
- Mặc định khi mới cài: **không tích gì**. ViVuView không tự chiếm định dạng nào; file vẫn mở được bằng ViVuView qua "Open With", kéo-thả, ⌘O.
- Dòng ghi chú cuối tab: "Bạn cũng có thể đổi trong Finder: chọn file → Get Info → Open with → Change All."

## 11. Trạng thái đặc biệt

- **Chưa mở ảnh:** cửa sổ 480×320pt nền đen giữa màn hình, dòng chữ "Kéo ảnh vào đây, bấm đúp hoặc ⌘O để mở". Nhấn đúp vào cửa sổ trống mở hộp chọn file (như ⌘O).
- **Mở app bằng một file (bấm đúp trong Finder, kéo vào Dock, dòng lệnh):** cửa sổ chưa hiện cho tới khi ảnh đầu tiên (hoặc thông báo lỗi) sẵn sàng, rồi hiện luôn đúng cỡ ảnh, giữa màn hình; không còn cửa sổ trống 480×320 nháy lên trước. Chờ quá `Tuning.launchRevealTimeout` (1 s, ảnh rất nặng) thì cửa sổ hiện trống với vòng xoay rồi co theo ảnh khi xong. Không dùng màn hình chờ (splash) có logo: app macOS không có, và nó chỉ thêm một khung nữa trước ảnh. Đang nạp file thì cửa sổ trống không ghi dòng gợi ý "Kéo ảnh vào đây…".
- **Đang nạp, chưa có hình nào:** giữ ảnh cũ; status bar ghi tên file mới + `đang nạp…`. Nếu quá 300ms: vòng xoay ở giữa (dưới).
- **Vòng xoay ở giữa** (giữa vùng ảnh, một cung trắng 22pt vừa quay đều vừa dài ra rồi ngắn lại, không có nền, quầng tối quanh nét như chữ trên thanh; vòng xoay hệ thống màu xám nhạt, khó thấy trên ảnh sáng). Hiện khi người dùng đang chờ điểm ảnh quá 300ms:
  - ảnh đang xem chưa nạp xong (`đang nạp…`), dù đang thấy ảnh cũ, thumbnail mờ hay cửa sổ trống. Đổi ảnh thì 300ms tính lại từ đầu, nên giữ phím lướt qua ảnh chưa nạp không làm vòng xoay nháy;
  - đã zoom quá độ nét đang có mà bản nét hơn chưa xong: pyramid đủ độ phân giải (`đang nạp chi tiết…`), decode đầy đủ, ô ở giữa màn hình (ảnh khổng lồ, SVG). Đang vừa cửa sổ thì ảnh đã nét, không hiện dù chi tiết đang dựng ngầm. Kéo ảnh mà chỉ mép chưa nét thì không hiện.
  - Không hiện khi mở Gallery. Hết chờ thì mờ đi.
- **Ảnh khổng lồ đang dựng:** ảnh mờ hiện trước; vạch tiến độ 2pt ở mép dưới ảnh (chưa làm: ImageIO không báo tiến độ decode); zoom vào khi bản đủ độ phân giải chưa xong thì có vòng xoay ở giữa; vùng đang zoom nét dần từng mảng.
- **File lỗi / không hỗ trợ:** biểu tượng cảnh báo + tên file + lý do ngắn; vẫn chuyển ảnh bình thường. Lý do (kể cả chi tiết trong "tệp hỏng (…)" từ bộ đọc TIFF/PSB/ImageIO) và hộp thoại không có GPU Metal đều được dịch như mọi chuỗi khác; chỉ thông báo lỗi hệ thống (`strerror`) giữ nguyên như hệ điều hành trả về.
- **Thư mục chỉ có 1 ảnh:** vuốt/phím chuyển ảnh làm ảnh nhún nhẹ rồi về chỗ cũ.
- **Hết thư mục** (khi không quay vòng): cùng hiệu ứng nhún.

## 12. Ngôn ngữ

- Có sẵn: English, Tiếng Việt, 简体中文, 繁體中文, 日本語, 한국어, Français, Deutsch, Español, Português (Brasil), Русский, Italiano.
- Mặc định macOS chọn theo danh sách ngôn ngữ ưa thích của người dùng; ngôn ngữ app không có thì dùng **tiếng Anh** (`CFBundleDevelopmentRegion = en`).
- Đổi riêng cho app: Settings → Chung → Ngôn ngữ (ghi `AppleLanguages` vào miền cài đặt của app, giống System Settings → Ngôn ngữ & Vùng → Ứng dụng), có hiệu lực khi mở lại app.
- Mỗi chuỗi trong mã có khoá theo vùng và tên (`settings.statusBar`, `menu.copyImage`, `error.truncated`) với văn bản tiếng Anh làm `defaultValue`; tiếng Anh là ngôn ngữ nguồn, tiếng Việt là một bản dịch như các ngôn ngữ khác, tất cả nằm trong `Resources/Localizable.xcstrings`. Khoá theo ngữ cảnh nên cùng một chữ ở hai chỗ (ví dụ "Luôn hiện" của thanh tiêu đề và của dải ảnh) được dịch riêng; sửa câu chữ không đổi khoá. Máy dùng ngôn ngữ app không có thì hiện tiếng Anh; một khoá thiếu bản dịch ở ngôn ngữ nào cũng hiện `defaultValue` tiếng Anh, không bao giờ hiện tên khoá. Tên định dạng, đơn vị, phím tắt và tên menu Finder giữ theo cách Apple dịch trong từng ngôn ngữ.
- Giao diện tiếng Việt không dùng từ tiếng Anh khi đã có từ Việt, theo cách gọi của macOS tiếng Việt (các mục menu hệ thống như "Toàn màn hình", "Sao chép" đã là tiếng Việt). Tài liệu này vẫn dùng tên tiếng Anh làm tên khái niệm. Bảng thuật ngữ:

  | Khái niệm | Trên giao diện |
  |---|---|
  | status bar | thanh trạng thái |
  | filmstrip | dải ảnh |
  | thumbnail | ảnh thu nhỏ |
  | gallery | lưới ảnh |
  | zoom | thu phóng; mức phóng; "khi đang phóng to" |
  | click / double-click | bấm / bấm đúp |
  | copy | sao chép |
  | panel (thông tin) | bảng thông tin |
  | fullscreen | toàn màn hình |
  | app | ứng dụng |
  | file | tệp |
  | tile, pyramid (dòng kỹ thuật ở bảng thông tin) | ô, kim tự tháp ảnh |
  | decode | giải mã |

  Giữ nguyên: Finder, Point, Pixel, RAW, RAM, GPU, Metal, ImageIO, Liquid Glass (tiếng Việt gọi là "Kính lỏng"). Các ngôn ngữ khác cũng dùng từ của chính ngôn ngữ đó, không để sót tiếng Anh (ví dụ gallery là Galerie / ギャラリー / 图库).
