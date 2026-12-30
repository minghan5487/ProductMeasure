# 商品尺寸 App（ProductMeasure）

用 iPhone Pro 的 LiDAR 自動量商品的長寬高，輸出白底商品圖和尺寸圖。

## 用法

1. 打開 App，慢慢移動手機，讓它認出桌面。
2. 把畫面中間的圓圈對準桌上的商品。App 會自動切出商品，畫出橘色 3D 框，並即時顯示長寬高。
3. 繞著商品慢慢移動一點，讓它從不同角度看到商品。
4. 框變綠色、手機震一下，就代表尺寸穩定了。按「完成」。
5. 結果頁有：
   - 尺寸圖
   - 白底去背商品圖
   - 帶 3D 框的畫面

   按「存到相簿」就能存下全部圖片。
6. 量下一個商品時，按「重新量」或「再量一個」。對準別的商品時，App 也會自動重來。

## 安裝到 iPhone（需要一台 Mac，免費）

1. Mac 上從 App Store 安裝 **Xcode**（15 以上）。
2. 把整個 `ProductMeasure.swiftpm` 資料夾放到 Mac 上，在 Xcode 用 File › Open 打開這個資料夾。
3. 用傳輸線把 iPhone 接到 Mac。iPhone 會問要不要信任這台電腦，選「信任」。
4. iPhone 打開開發者模式：設定 › 隱私權與安全性 › 開發者模式，打開後依指示重新開機。
5. 在 Xcode 左邊點專案，找到 **Signing & Capabilities**：
   - Team 選你的 Apple ID（沒有的話按 Add Account 登入，選「Personal Team」）。
   - 如果 Bundle Identifier 跟別人重複，把 `com.example.productmeasure` 改成你自己的名字，例如 `com.你的名字.productmeasure`。
6. Xcode 上方的裝置選你的 iPhone，按 ▶︎ 執行。
7. 第一次執行時，iPhone 會說「不受信任的開發者」。到 設定 › 一般 › VPN 與裝置管理，點你的 Apple ID，選「信任」，再回 Xcode 按一次 ▶︎。

免費帳號裝的 App 每 7 天要用 Xcode 重新安裝一次。付費開發者帳號（年費 99 美元）可以用一年，也能用 TestFlight 安裝。

## 準度

- LiDAR 單次的深度誤差大約幾公釐到 1 公分。App 會累積多個角度、去掉飛點來降低誤差，但沒辦法保證 1mm。要精準到毫米，請用尺複核。
- 方形、不反光、比手掌大的商品最準。很小（小於 3 公分）、透明、鏡面、純黑吸光的商品會不準或量不到。
- 量出來的是外接方盒，瓶子之類的形狀是近似值。

## 如果 Xcode 報錯

- 說 `.camera` 這個 icon 不存在：把 Package.swift 裡的 `.placeholder(icon: .camera)` 改成 `.placeholder(icon: .box)`。
- 其他編譯錯誤：把錯誤訊息整段貼給 Claude。

## 檔案說明

- `Measurer.swift`：量測核心，包含深度點反投影、找桌面、切出商品、體素累積、外接盒、穩定判斷。
- `MeasureModel.swift`：AR 相機、每幀資料處理、3D 框顯示、拍攝結果。
- `ImageMaker.swift`：白底去背（Apple Vision）和尺寸圖。
- `ContentView.swift`：畫面。
