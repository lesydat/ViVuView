# ViVuView

Trình xem ảnh cực nhanh cho macOS (Swift + AppKit + Metal), phong cách LilyView, mở được ảnh khổng lồ vài GB.

## Đọc trước mỗi mốc

- `docs/PLAN.md`: quyết định đã chốt, các mốc M0–M10, quy tắc, nghiệm thu cuối.
- `docs/TECH_SPEC.md`: kiến trúc và thiết kế kỹ thuật.
- `docs/UI_SPEC.md`: giao diện, cử chỉ, phím tắt, Settings.

Ba tài liệu này là nguồn thiết kế duy nhất. Cần lệch khỏi tài liệu thì sửa tài liệu trong cùng commit và nêu lý do.

**Mốc hiện tại:** M0–M10 xong. Còn lại: các mục "chưa kiểm chứng" trong bảng nghiệm thu (`docs/PLAN.md` mục 7) chờ người dùng thử tay theo `docs/TEST_CHECKLIST.md`. Phát hành Homebrew để sau: `docs/PLAN.md` mục 8.

Dữ liệu thử: `swift run -c release vivu-bench make-fixtures <thư mục ngoài repo> [--huge]`.

## Lệnh

```bash
swift build                      # debug (cần Vendor/: chạy Scripts/build-libtiff.sh một lần)
swift test                       # Swift Testing: ViVuCoreTests, ViVuRenderTests
Scripts/build-libtiff.sh         # libtiff/libjpeg-turbo/zstd tĩnh universal vào Vendor/ (cần cmake; bundle.sh tự gọi)
Scripts/bundle.sh [--arch arm64|x86_64]  # build/ViVuView.app, universal arm64 + x86_64, ký ad-hoc, kiểm otool -L; --arch cắt còn một kiến trúc (Scripts/thin.sh)
Scripts/dmg.sh [--no-build] [--arch arm64|x86_64|split|all]  # bundle.sh rồi đóng build/ViVuView-<phiên bản>[-<arch>].dmg (kéo thả vào Applications); split ra cả hai bản một kiến trúc, all ra cả ba
Scripts/cask.sh [--split] [--tap <thư mục>] # cask Homebrew cho tap riêng (version, sha256 từ DMG; postflight gỡ quarantine); --split: một cask cho hai DMG tách
build/ViVuView.app/Contents/MacOS/ViVuView --script Tests/Scripts/smoke.txt          # smoke, ghi build/smoke/*.png
arch -x86_64 build/ViVuView.app/Contents/MacOS/ViVuView --script Tests/Scripts/smoke.txt  # lát Intel qua Rosetta
Scripts/strings.sh               # cập nhật Resources/Localizable.xcstrings từ mã nguồn, liệt kê chuỗi thiếu bản dịch ở từng ngôn ngữ (12 ngôn ngữ, UI_SPEC §12)
swift run vivu-bench <lệnh>      # đo decode không cần cửa sổ
build/ViVuView.app/Contents/MacOS/ViVuView --bench-navigate <thư mục> [--count N]   # đo chuyển ảnh trong app thật
build/ViVuView.app/Contents/MacOS/ViVuView --bench-tap <thư mục> [--interval ms] [--settle s]   # bấm → có hiệu ứng, đo phím trễ và main thread bị chặn
build/ViVuView.app/Contents/MacOS/ViVuView --bench-open <file> | --bench-idle <file> | --bench-zoom <ảnh lớn> [--wait s]   # --wait: nhìn ảnh vừa cửa sổ s giây rồi mới phóng 100%
build/ViVuView.app/Contents/MacOS/ViVuView --bench-pan <file svg> [--zoom pct] [--speed pt/s] [--hold s] [--repeat N]   # SVG phóng to: giữ tay kéo s giây rồi quán tính, phần nét lúc di chuyển, thời gian tới khi nét
```

Mỗi mốc phải qua `Scripts/check.sh` (test + bundle universal + mọi kịch bản trong `Tests/Scripts/` trên cả arm64 và x86_64 qua Rosetta, chạy với giao diện tiếng Việt; thêm `Tests/Scripts/lang/` kiểm ngôn ngữ); xem lại ảnh snapshot trong `build/smoke/`; ghi số đo vào `docs/BENCH.md`.

Kịch bản (`--script`): `open`, `expect-loaded`, `expect-error`, `expect <chuỗi trong trạng thái>`, `key <phím>` (ví dụ `right`, `cmd+right`, `backslash`, `0`), `action <lệnh hoặc hover/unhover/click>`, `wait <ms>`, `snapshot <png>`, `copy-file <nguồn> <đích>` (tên đích lưu đúng dạng Unicode như viết, không có dấu cách), `remove-file <đường dẫn>`, `print`, `quit`. Thêm `action key-event:<keyCode>:<ký tự>` (sự kiện phím thật, thử bố cục khác) `action menu-state:<lệnh>:<on|off|disabled>` `action menu-key:<ký tự>` (mục menu ⌘<ký tự>, kiểm như menu rồi gửi tới cửa sổ) `action filter:<chữ>` (gõ vào ô lọc của Gallery, mở Gallery và ô lọc nếu cần), `action window-size:<rộng>x<cao>` (đổi cỡ cửa sổ, pt), `action panel-ratio:<tỉ lệ|screen>` (pixel tấm nền / pixel bộ đệm; kịch bản mặc định 1), `action settings-scroll:<pt>` (sự kiện cuộn chuột vào giữa cửa sổ Cài đặt) và `action settings-scrolled` (lỗi nếu form của tab đang mở chưa cuộn).

## Cấu trúc

- `Sources/ViVuCore`: logic thuần, không import AppKit, có test.
- `Sources/ViVuRender`: Metal, không phụ thuộc cửa sổ, test bằng vẽ ngoài màn hình.
- `Sources/ViVuView`: lớp app AppKit mỏng (+ SwiftUI cho Settings, panel thông tin). `Debug/ScriptRunner.swift` xử lý `--script`.
- `Sources/ViVuBench`: `vivu-bench`.
- `Tests/Scripts`: kịch bản giao diện cho `--script`.

## Quy tắc (tóm tắt PLAN mục 5)

- macOS 14+, universal. API mới hơn macOS 14 chỉ dùng trong `OverlayBackground`. Khoá dùng `OSAllocatedUnfairLock`, không dùng `Synchronization.Mutex`.
- Swift 6 language mode. Lỗi concurrency tốn quá 3 lượt sửa thì ghi `docs/OPEN_ISSUES.md`; không rải `@unchecked Sendable` / `nonisolated(unsafe)`.
- Không decode, đọc file hay `stat` trên main thread.
- Hằng số chỉnh được ở `Tuning.swift`; tuỳ chọn người dùng ở `Settings.swift`.
- Chỉ cache trong RAM, không ghi cache ra đĩa. Không thêm thư viện ngoài ngoài libtiff (build tĩnh, M8).
- Bộ đọc riêng (TIFF/PSB) lỗi thì rơi về ImageIO, không crash. SVG đi qua hook `VectorImage` (NSImage ở lớp app; file có `<style>`/`foreignObject` vẽ bằng WebKit, TECH_SPEC §4.5).
- Chuỗi giao diện: `String(localized: "vùng.tên", defaultValue: "English")` (TECH_SPEC §1), tiếng Anh là ngôn ngữ nguồn; không dùng câu chữ làm khoá. Chuỗi mới phải có bản dịch cho mọi ngôn ngữ còn lại trong catalog (cả tiếng Việt); danh sách ngôn ngữ khớp giữa `bundle.sh`, `strings.sh`, `AppLanguage.all`.
- Mốc sau chậm hơn mốc trước quá 20% trong `docs/BENCH.md` là lỗi.
- Báo cáo trung thực: chưa kiểm được thì ghi "chưa kiểm chứng".
- Commit trên `develop`, mỗi mốc một commit; không push khi chưa được yêu cầu.
