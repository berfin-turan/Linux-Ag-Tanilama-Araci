# Linux Ağ Tanılama Aracı

BLM0365 Linux Araçları ve Kabuk Programlama dersi dönem projesi (3.6 Ağ Tanılama Aracı).

Bash ile yazılmış, Pardus üzerinde çalışan bir ağ tanılama aracıdır. Üç çalışma kipi (grafik arayüz, terminal menüsü ve arayüzsüz komut satırı) aynı fonksiyonları kullanır.

## Video

YouTube tanıtım videosu: https://youtu.be/oz2FJMFx4Kw

## Özellikler

- IP adresi, ağ geçidi ve DNS sunucularını gösterme
- Sunucu listesi için ping (erişilebilirlik) testi
- Alan adı çözümleme (DNS) testi
- Hedef sunucuda TCP port testi
- Bilgisayarda dinlenen portları ve kullanan programları listeleme
- Başarılı/başarısız özet raporu (metin dosyası ve CSV)
- Cron ile otomatik rapor üretme
- Tarih damgalı log ve ayrı hata logu
- Ağ sağlık puanı (100 üzerinden), önceki ölçümle karşılaştırma, soruna özel öneriler ve riskli port analizi (`--analiz`)

## Kurulum

```bash
sudo apt update
sudo apt install git iproute2 iputils-ping netcat-openbsd dnsutils whiptail zenity cron
git clone git@github.com:berfin-turan/Linux-Ag-Tanilama-Araci.git
cd Linux-Ag-Tanilama-Araci
chmod +x AgTanilama.sh
```

## Bağımlılıklar

| Program | Paket | Görevi |
|---|---|---|
| ip, ss | iproute2 | IP, ağ geçidi, dinlenen portlar |
| ping | iputils-ping | Erişilebilirlik testi |
| nc | netcat-openbsd | Port testi |
| host | dnsutils | DNS çözümleme |
| whiptail | whiptail | TUI |
| zenity | zenity | GUI |
| crontab | cron | Zamanlama |

## Kullanım

### Grafik arayüz (GUI)

```bash
./AgTanilama.sh --gui
```

![GUI](ekran_goruntuleri/gui.png)

### Terminal arayüzü (TUI)

```bash
./AgTanilama.sh --tui
```

![TUI](ekran_goruntuleri/tui.png)

### Komut satırı (CLI)

```bash
./AgTanilama.sh --bilgi
./AgTanilama.sh --ping 8.8.8.8
./AgTanilama.sh --dns github.com
./AgTanilama.sh --port github.com 443
./AgTanilama.sh --portlar
sudo ./AgTanilama.sh --portlar
./AgTanilama.sh --rapor
./AgTanilama.sh --analiz
./AgTanilama.sh --yardim
```

![CLI](ekran_goruntuleri/cli.png)

### Cron

```bash
./AgTanilama.sh --cron-ekle
./AgTanilama.sh --cron-goster
./AgTanilama.sh --cron-kaldir
```

Rapor aralığı `ayarlar.conf` içindeki `CRON_ARALIK` değeriyle (dakika) belirlenir.

## Ayarlar

`ayarlar.conf` dosyasında ping, DNS ve port hedefleri, ping paket sayısı, zaman aşımı ve cron aralığı bulunur. Başka bir ayar dosyası için `AG_TANILAMA_AYAR` ortam değişkeni kullanılabilir.

## Çıktı dosyaları

- `logs/AgTanilama.log`: yapılan işlemler
- `logs/hatalar.log`: hatalar
- `logs/cron.log`: cron çalıştırmalarının çıktısı
- `reports/rapor_TARIH.txt`: metin raporu
- `reports/rapor.csv`: her rapor için bir satır (LibreOffice Calc ile açılabilir)

## Zorunlu Özellikler Tablosu

| No | Özellik | Dosya | Satır (fonksiyon) |
|----|---------|-------|-------------------|
| 1 | Üç çalışma kipi | AgTanilama.sh | gui_menu: 921, tui_menu: 574, CLI (ana): 971 |
| 2 | Cron ile zamanlama | AgTanilama.sh | cron_ekle: 480, cron_kaldir: 505 |
| 3 | Log tutma (>> ve 2>>) | AgTanilama.sh | log_yaz: 43, hata_yaz: 50, 2>>: 69 |
| 4 | Fonksiyonlar | AgTanilama.sh | ip_bilgisi: 143, ping_dene: 209, islem_calistir: 537 |
| 5 | if, case, döngü | AgTanilama.sh | if: 27, case: 538, for: 251 |
| 6 | Dizi | AgTanilama.sh, ayarlar.conf | PING_HEDEFLERI: 19, GEREKLI_ARACLAR: 61 |
| 7 | Pipe zinciri (3+ komut) | AgTanilama.sh | ip_bilgisi: 146, dinlenen_portlari_goster: 402 |
| 8 | Düzenli ifade | AgTanilama.sh | alan_adi_gecerli_mi: 127, gateway_bilgisi: 163 |
| 9 | Ayarlar | ayarlar.conf, AgTanilama.sh | source: 29, ortam değişkeni: 13 |
| 10 | Hata kontrolü | AgTanilama.sh | bagimlilik_kontrol: 64, yetki_uyarisi: 89, port_gecerli_mi: 100 |

## Ek Özellik: Ağ Sağlık Puanı ve Güvenlik Analizi

`./AgTanilama.sh --analiz` komutu (veya TUI/GUI menüsündeki son seçenek) şunları yapar:

- Ping, DNS, port ve ağ geçidi sonuçlarından 100 üzerinden sağlık puanı üretir.
- Puanı `reports/puan_gecmisi.csv` dosyasına kaydeder ve önceki ölçümle karşılaştırır (iyileşme veya kötüleşme).
- Başarısız testlere göre sorun giderme önerileri verir.
- Dışarıya açık dinlenen portları tarar; Telnet, FTP, SMB, RDP gibi riskli portları uyarır.
- Puan düşükse masaüstü bildirimi gönderir (`notify-send`).

## Bilinen Sınırlamalar

- Birçok sunucu ping (ICMP) paketlerine cevap vermez. Bu durumda ping başarısız görünür ama DNS ve port testi sunucunun ayakta olduğunu gösterebilir.
- Alan adı doğrulaması yalnızca ASCII harf, rakam ve tire kabul eder. Türkçe karakterli adlar için Punycode (xn--) karşılığı yazılmalıdır.
- Türkçe dil ayarında harf aralıklarının bozulmaması için alan adı doğrulamasında `LC_ALL=C` kullanılır.
- Dinlenen portlarda program adı için root yetkisi gerekir (`sudo`).
