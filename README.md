# 照片搬家

把 iPhone 的照片與影片以**原始檔**傳到電腦的指定資料夾，電腦確認存好後，再從手機刪除。
只走你家的 Wi-Fi，不經過任何雲端。需要 iOS 15 以上。

## 安裝

### 1. 電腦

| 電腦 | 檔案 |
|---|---|
| Windows | `PhotoMover-Windows.exe` |
| Mac（M 系列） | `PhotoMover-Mac-AppleSilicon` |
| Mac（Intel） | `PhotoMover-Mac-Intel` |
| Linux | `PhotoMover-Linux` |

**Windows**：點兩下執行。若出現「Windows 已保護您的電腦」，按「其他資訊 › 仍要執行」（因為程式沒有付費簽章）。
防火牆詢問時，勾選「私人網路」並允許。

**Mac**：在終端機執行（換成你的檔名）：

```bash
cd ~/Downloads && xattr -c PhotoMover-Mac-AppleSilicon && chmod +x PhotoMover-Mac-AppleSilicon && ./PhotoMover-Mac-AppleSilicon
```

第一次會跳出視窗讓你選資料夾，之後會記住。視窗上會顯示**位址**和 **8 碼配對碼**。
在視窗輸入 `c` 可換資料夾、`n` 換配對碼、`q` 結束。

### 2. iPhone

- **加入來源**：在 SideStore 或 LiveContainer 的「來源」貼上
  `https://raw.githubusercontent.com/LAZYMAOUSE/PhotoMover/main/apps.json`
- **LiveContainer**：把 `PhotoMover.ipa` 存到「檔案」，在 LiveContainer 按 `+` 選它。
- **SideStore**：在 My Apps 按 `+` 選 `PhotoMover.ipa`。

打開後允許「照片（完整取用）」和「區域網路」。從 LiveContainer 開啟時，這些權限是給 LiveContainer 的，
之後要改請到「設定 › LiveContainer」。

## 使用

1. 電腦端視窗開著，手機連同一個 Wi-Fi。
2. App 會自動搜尋電腦，點選後輸入配對碼，按「連接」（只需一次）。
3. 點選或滑動選取照片，按「傳送並刪除」。傳送時 App 要留在畫面上。
4. 傳完後 iOS 會問是否刪除，按「刪除」。這個確認視窗是 iOS 強制的，任何 App 都無法跳過，但整批只會問一次。

刪除的照片會在「最近刪除」保留 30 天；要立刻騰出空間，請到「照片 › 最近刪除」清空。

> **有開 iCloud 照片的話**，刪除會同步到 iCloud 和其他裝置。只想騰出手機空間、想留著 iCloud 那份的話，不要用刪除。

## 怎麼確保無損、不會刪錯

- 直接讀照片圖庫裡的原始位元組，不轉檔、不壓縮；EXIF、GPS、HDR、RAW、ProRes 都原封不動。
- 手機與電腦各自計算 SHA-256。電腦寫入硬碟、改成正式檔名後會**重新讀檔再算一次**，全部相符才算成功。
- 一張照片的所有檔案都成功才會列入刪除；傳送途中被編輯過的不會刪。
- 電腦上絕不覆寫既有檔案：同名同內容就沿用，同名不同內容會存成 `IMG_0001_2.HEIC`。
- 回應用配對碼簽章，冒充的電腦無法騙手機刪照片。

傳送內容本身沒有加密，請在自己信任的 Wi-Fi 使用，不要用公共網路。

### 電腦上會看到的檔案

| 檔案 | 內容 |
|---|---|
| `IMG_0001.HEIC` | 原始照片 |
| `IMG_0001.MOV` | Live Photo 的影片部分 |
| `IMG_0001.DNG` | RAW |
| `IMG_0001_edited.HEIC` | 你在「照片」編輯後的樣子 |
| `IMG_0001.AAE` | 編輯步驟 |

相簿分類、「喜好項目」、人物這些屬於 iPhone 圖庫的資料，不在照片檔案裡，不會一起傳。

## 限制

- 每個檔案會先在手機暫存再傳送，手機剩餘空間要比最大的那支影片大。
- 原檔在 iCloud 上（開了「最佳化 iPhone 儲存空間」）會先下載再傳，會比較久。
- 連拍選到一張就會整組一起傳，因為 iOS 刪除時也是整組處理。
- 「已隱藏」相簿不會列出。

## 自己編譯

```bash
server/build.sh
```

```bash
SDK=/path/to/iPhoneOS16.5.sdk ios/build.sh
```

Mac 有 Xcode 時不用設定 `SDK`。電腦端測試：在 `server` 執行 `go test ./...`。
