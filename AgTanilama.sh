#!/bin/bash
#----------------------------------------------
#Linux Ağ Tanılama Aracı 
#GUI (Zenity), TUI (whiptail) ve CLI kipleri aynı fonksiyonları kullanır.
#----------------------------------------------

SURUM="1.0"
PROJE_DIZINI="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"

#Cron ortamında PATH kısıtlıdır; ip, ss gibi programlar bulunsun diye eklenir.
PATH="$PATH:/usr/sbin:/sbin:/usr/local/sbin"

#Dışarıdan AG_TANILAMA_AYAR ortam değişkeni verilmişse o kullanılır. Verilmemişse varsayılan ayarlar.conf seçilir.
AYAR_DOSYASI="${AG_TANILAMA_AYAR:-$PROJE_DIZINI/ayarlar.conf}"

#Varsayılan değerler (ayar dosyası bulunamazsa bunlar geçerli)
LOG_DIZINI="$PROJE_DIZINI/logs"
RAPOR_DIZINI="$PROJE_DIZINI/reports"
PING_HEDEFLERI=("1.1.1.1")
DNS_HEDEFLERI=("pardus.org.tr")
PORT_HEDEFLERI=("pardus.org.tr:443")
PING_SAYISI=2
ZAMAN_ASIMI=3
CRON_ARALIK=30

#-----Ayarlar dosyasını okuma-----
if [[ -f "$AYAR_DOSYASI" ]]; then
    # shellcheck source=/dev/null
    source "$AYAR_DOSYASI"
else
    echo "UYARI: Ayarlar dosyası bulunamadı($AYAR_DOSYASI), varsayılan değerler kullanılıyor." >&2
fi

mkdir -p "$LOG_DIZINI" "$RAPOR_DIZINI"
LOG_DOSYASI="$LOG_DIZINI/AgTanilama.log"
HATA_DOSYASI="$LOG_DIZINI/hatalar.log"

#----------------------------------------------
#Log fonksiyonları
#----------------------------------------------

#Kullanım: log_yaz BILGI "mesaj"
log_yaz() {
    local seviye="$1"
    shift
    echo "[$(date '+%Y-%m-%d %H:%M:%S')] [$seviye] $*" >> "$LOG_DOSYASI"
}

#Hatayı hem ekrana hem log dosyalarına yazar
hata_yaz() {
    echo "HATA: $*" >&2
    echo "[$(date '+%Y-%m-%d %H:%M:%S')] $*" >> "$HATA_DOSYASI"
    log_yaz "HATA" "$*"
}

#----------------------------------------------
#Kontrol fonksiyonları
#----------------------------------------------

#Betiğin ihtiyaç duyduğu programlar
GEREKLI_ARACLAR=("ip" "ping" "nc" "host" "ss" "awk" "grep" "sed")

#Gerekli programlar kurulu mu? Eksik varsa 1 döndürür.
bagimlilik_kontrol() {
    local eksikler=()
    local arac

    for arac in "${GEREKLI_ARACLAR[@]}"; do
        if ! command -v "$arac" >/dev/null 2>> "$HATA_DOSYASI"; then
            eksikler+=("$arac")
        fi
    done
    if (( ${#eksikler[@]} > 0 )); then
        hata_yaz "Eksik program(lar): ${eksikler[*]}"
        echo "Kurmak için: sudo apt install iproute2 iputils-ping netcat-openbsd dnsutils" >&2
        return 1
    fi

    log_yaz "BILGI" "Bağımlılık kontrolü başarılı."
    return 0
}

#Betik root olarak mı çalışıyor? (EUID 0 ise root)
root_mu() {
    (( EUID == 0 ))
}

#Yetki gerektiren işlemlerden önce çağrılır.
yetki_uyarisi() {
    if ! root_mu; then
        echo "UYARI: Root yetkisi yok, program adları eksik görünebilir." >&2
        echo "Tam sonuç için: sudo ./AgTanilama.sh --portlar" >&2
        log_yaz "UYARI" "Root yetkisi olmadan çalışıldı."
        return 1
    fi
    return 0
}

#Port numarası 1-65535 arasında bir sayı mı?
port_gecerli_mi() {
    local port="$1"

    [[ "$port" =~ ^[0-9]{1,5}$ ]] || return 1
    (( 10#$port >= 1 && 10#$port <= 65535 ))
}

#Dört bölümlü IPv4 adresi mi? Her bölüm 0-255 arasında olmalı.
ip_gecerli_mi() {
    local ip="$1"
    local oktetler=()
    local oktet
    local IFS=.

    [[ "$ip" =~ ^([0-9]{1,3}\.){3}[0-9]{1,3}$ ]] || return 1
    read -ra oktetler <<< "$ip"
    for oktet in "${oktetler[@]}"; do
        (( 10#$oktet <= 255 )) || return 1
    done
    return 0
}

#Alan adı geçerli mi? (örnek: pardus.org.tr) localhost da kabul edilir.
#LC_ALL=C: Türkçe dil ayarında harf aralıklarının bozulmasını önler.
alan_adi_gecerli_mi() {
    local ad="$1"
    local LC_ALL=C
    local desen='^([a-zA-Z0-9]([a-zA-Z0-9-]{0,61}[a-zA-Z0-9])?\.)+[a-zA-Z]{2,63}$'

    [[ "$ad" == "localhost" ]] && return 0
    [[ "$ad" =~ $desen ]]
}

#Hedef IP ya da alan adı olabilir
host_gecerli_mi() {
    ip_gecerli_mi "$1" || alan_adi_gecerli_mi "$1"
}

#----------------------------------------------
#Ağ bilgisi (IP, ağ geçidi, DNS)
#----------------------------------------------

#Arayüzleri ve IPv4 adreslerini listeler (loopback hariç). 4 komutluk pipe zinciri.
ip_bilgisi() {
    local cikti

    cikti=$(ip -4 -brief address 2>> "$HATA_DOSYASI" \
        | grep -v '^lo ' \
        | awk '{printf " %-14s %s\n", $1, $3}' \
        | sed -E 's#/[0-9]+$##')

    if [[ -z "$cikti" ]]; then
        hata_yaz "IPv4 adresi bulunamadı, ağ bağlantısını kontrol edin."
        return 1
    fi
    echo "$cikti"
    log_yaz "BILGI" "IP adresleri görüntülendi."
}

#Varsayılan ağ geçidinin IP adresini yazdırır.
gateway_bilgisi() {
    local gw
    gw=$(ip route show default 2>> "$HATA_DOSYASI" \
        | grep -oE 'via ([0-9]{1,3}\.){3}[0-9]{1,3}' \
        | awk '{print $2}' \
        | head -n 1)

    if [[ -z "$gw" ]]; then
        hata_yaz "Varsayılan ağ geçidi bulunamadı."
        return 1
    fi
    echo " $gw"
    log_yaz "BILGI" "Ağ geçidi: $gw"
}

#Sistemin kullandığı DNS sunucularını listeler
dns_bilgisi() {
    local dosya="/etc/resolv.conf"
    local sunucular
    if [[ ! -r "$dosya" ]]; then
        hata_yaz "$dosya okunamadı."
        return 1
    fi
    sunucular=$(grep -E '^nameserver[[:space:]]+' "$dosya" | awk '{print " " $2}')
    if [[ -z "$sunucular" ]]; then
        hata_yaz "DNS sunucusu tanımlı değil."
        return 1
    fi
    echo "$sunucular"
    log_yaz "BILGI" "DNS sunucuları görüntülendi."
}

#IP, ağ geçidi ve DNS bilgilerini başlıklarla birlikte gösterir.
ag_bilgisi_goster() {
    echo "=== IP Adresleri ==="
    ip_bilgisi
    echo
    echo "=== Ağ Geçidi ==="
    gateway_bilgisi
    echo
    echo "=== DNS Sunucuları ==="
    dns_bilgisi
}

#----------------------------------------------
#Ping
#----------------------------------------------

#Tek bir hedefe ping atar. Başarılıysa 0, değilse 1, hatalı girdide 2 döndürür.
ping_dene() {
    local hedef="$1"

    if ! host_gecerli_mi "$hedef"; then
        hata_yaz "Ping için geçersiz hedef: '$hedef'"
        return 2
    fi
    if ping -c "$PING_SAYISI" -W "$ZAMAN_ASIMI" "$hedef" >/dev/null 2>> "$HATA_DOSYASI"; then
        log_yaz "BILGI" "Ping başarılı: $hedef"
        return 0
    fi
    log_yaz "UYARI" "Ping başarısız: $hedef"
    return 1
}

#Ping sonucunu [BASARILI] / [BASARISIZ] olarak yazdırır, çıkış kodunu korur.
ping_sonucu_yaz() {
    local hedef="$1"
    local kod
    ping_dene "$hedef"
    kod=$?
    case "$kod" in
        0) echo " [BASARILI] $hedef" ;;
        1) echo " [BASARISIZ] $hedef" ;;
        *) echo " [GECERSIZ] $hedef" ;;
    esac
    return "$kod"
}

#Ping sonuçlarının sayaçları (özet raporda kullanılır)
PING_BASARILI=0
PING_BASARISIZ=0

#Ayar dosyasındaki tüm ping hedeflerini sırayla test eder.
ping_listesi_calistir() {
    local hedef
    PING_BASARILI=0
    PING_BASARISIZ=0
    if (( ${#PING_HEDEFLERI[@]} == 0 )); then
        hata_yaz "Ayar dosyasında ping hedefi tanımlı değil."
        return 1
    fi
    for hedef in "${PING_HEDEFLERI[@]}"; do
        if ping_sonucu_yaz "$hedef"; then
            ((PING_BASARILI++))
        else
            ((PING_BASARISIZ++))
        fi
    done
    echo
    echo " Başarılı: $PING_BASARILI  Başarısız: $PING_BASARISIZ"
    log_yaz "BILGI" "Ping listesi tamamlandı. Başarılı=$PING_BASARILI Başarısız=$PING_BASARISIZ"
}

#----------------------------------------------
#DNS
#----------------------------------------------

#Alan adını çözer, bulunan IPv4 adreslerinden ilkini COZULEN_IP'ye yazar.
#Başarılıysa 0, çözülemezse 1, hatalı girdide 2 döndürür.
dns_coz() {
    local ad="$1"
    local ciktilar
    if ! host_gecerli_mi "$ad"; then
        hata_yaz "DNS için geçersiz hedef: '$ad'"
        return 2
    fi
    ciktilar=$(host -W "$ZAMAN_ASIMI" -t A "$ad" 2>> "$HATA_DOSYASI" \
        | grep -oE '([0-9]{1,3}\.){3}[0-9]{1,3}')
    if [[ -z "$ciktilar" ]]; then
        log_yaz "UYARI" "DNS çözülemedi: $ad"
        return 1
    fi
    COZULEN_IP=$(echo "$ciktilar" | head -n 1)
    log_yaz "BILGI" "DNS çözüldü: $ad -> $COZULEN_IP"
    return 0
}

#DNS sonucunu ekrana yazdırır, dns_coz'un çıkış kodunu korur.
dns_sonucu_yaz() {
    local ad="$1"
    local kod
    COZULEN_IP=""
    dns_coz "$ad"
    kod=$?

    case "$kod" in
        0) echo " [BASARILI] $ad -> $COZULEN_IP" ;;
        1) echo " [BASARISIZ] $ad -> (çözülemedi)" ;;
        *) echo " [GECERSIZ] $ad" ;;
    esac
    return "$kod"
}

#DNS sonuçlarının sayaçları
DNS_BASARILI=0
DNS_BASARISIZ=0

#Ayar dosyasındaki tüm alan adlarını sırayla çözer.
dns_listesi_calistir() {
    local ad
    DNS_BASARILI=0
    DNS_BASARISIZ=0
    if (( ${#DNS_HEDEFLERI[@]} == 0 )); then
        hata_yaz "Ayar dosyasında DNS hedefi tanımlı değil."
        return 1
    fi
    for ad in "${DNS_HEDEFLERI[@]}"; do
        if dns_sonucu_yaz "$ad"; then
            ((DNS_BASARILI++))
        else
            ((DNS_BASARISIZ++))
        fi
    done
    echo
    echo " Başarılı: $DNS_BASARILI  Başarısız: $DNS_BASARISIZ"
    log_yaz "BILGI" "DNS listesi tamamlandı. Başarılı=$DNS_BASARILI Başarısız=$DNS_BASARISIZ"
}

#----------------------------------------------
#Port kontrolü
#----------------------------------------------

#Hedefin portuna TCP bağlantısı dener.
#Açıksa 0, kapalı/erişilemezse 1, hatalı girdide 2 döndürür.
port_dene() {
    local hedef="$1"
    local port="$2"

    if ! host_gecerli_mi "$hedef"; then
        hata_yaz "Port testi için geçersiz hedef: '$hedef'"
        return 2
    fi
    if ! port_gecerli_mi "$port"; then
        hata_yaz "Port testi için geçersiz port: '$port'"
        return 2
    fi
    if nc -z -w "$ZAMAN_ASIMI" "$hedef" "$port" >/dev/null 2>> "$HATA_DOSYASI"; then
        log_yaz "BILGI" "Port açık: $hedef:$port"
        return 0
    fi
    log_yaz "UYARI" "Port kapalı veya erişilemiyor: $hedef:$port"
    return 1
}

#Port sonucunu [ACIK] / [KAPALI] olarak yazdırır, çıkış kodunu korur.
port_sonucu_yaz() {
    local hedef="$1"
    local port="$2"
    local kod
    port_dene "$hedef" "$port"
    kod=$?
    case "$kod" in
        0) echo " [ACIK] $hedef:$port" ;;
        1) echo " [KAPALI] $hedef:$port" ;;
        *) echo " [GECERSIZ] $hedef:$port" ;;
    esac
    return "$kod"
}

#Port sonuçlarının sayaçları
PORT_ACIK=0
PORT_KAPALI=0

#Ayar dosyasındaki "hedef:port" kayıtlarını sırayla test eder.
port_listesi_calistir() {
    local kayit hedef port
    PORT_ACIK=0
    PORT_KAPALI=0
    if (( ${#PORT_HEDEFLERI[@]} == 0 )); then
        hata_yaz "Ayar dosyasında port hedefi tanımlı değil."
        return 1
    fi
    for kayit in "${PORT_HEDEFLERI[@]}"; do
        hedef="${kayit%:*}"
        port="${kayit##*:}"
        if port_sonucu_yaz "$hedef" "$port"; then
            ((PORT_ACIK++))
        else
            ((PORT_KAPALI++))
        fi
    done
    echo
    echo " Açık: $PORT_ACIK  Kapalı/Erişilemeyen: $PORT_KAPALI"
    log_yaz "BILGI" "Port listesi tamamlandı. Açık=$PORT_ACIK Kapalı=$PORT_KAPALI"
}

#Bilgisayarda dinlenen TCP/UDP portlarını ve kullanan programı listeler.
#ss çıktısı awk, sed ve sort ile işlenir (4 komutluk pipe zinciri).
dinlenen_portlari_goster() {
    local cikti

    yetki_uyarisi
    cikti=$(ss -H -lntup 2>> "$HATA_DOSYASI" \
        | awk '{p=$7; if (p=="") p="-"; printf "  %-5s %-26s %s\n", $1, $5, p}' \
        | sed -E 's/users:\(\("([^"]+)".*/\1/' \
        | sort -u)

    if [[ -z "$cikti" ]]; then
        hata_yaz "Dinlenen port bilgisi alınamadı."
        return 1
    fi
    printf "  %-5s %-26s %s\n" "TUR" "ADRES:PORT" "PROGRAM"
    echo "$cikti"
    log_yaz "BILGI" "Dinlenen portlar listelendi."
}

#----------------------------------------------
#Özet ve rapor
#----------------------------------------------

#Başarılı / başarısız toplamlarını özet olarak yazdırır.
ozet_yaz() {
    local basarili=$(( PING_BASARILI + DNS_BASARILI + PORT_ACIK ))
    local basarisiz=$(( PING_BASARISIZ + DNS_BASARISIZ + PORT_KAPALI ))

    echo "=== ÖZET ==="
    echo " Ping  : $PING_BASARILI başarılı, $PING_BASARISIZ başarısız"
    echo " DNS   : $DNS_BASARILI başarılı, $DNS_BASARISIZ başarısız"
    echo " Port  : $PORT_ACIK açık, $PORT_KAPALI kapalı/erişilemeyen"
    echo " TOPLAM: $basarili başarılı, $basarisiz başarısız"
}

#Tüm kontrolleri sırayla çalıştırır ve özetle bitirir.
tum_testleri_calistir() {
    echo "Ağ Tanılama Raporu - $(date '+%Y-%m-%d %H:%M:%S')"
    echo
    echo "=== IP, Ağ Geçidi ve DNS Bilgisi ==="
    ag_bilgisi_goster
    echo
    echo "=== Ping Testleri ==="
    ping_listesi_calistir
    echo
    echo "=== DNS Testleri ==="
    dns_listesi_calistir
    echo
    echo "=== Port Testleri ==="
    port_listesi_calistir
    echo
    echo "=== Dinlenen Portlar ==="
    dinlenen_portlari_goster
    echo
    ozet_yaz
}

#Tam tanılamayı reports/ altına metin dosyası ve CSV satırı olarak kaydeder.
rapor_olustur() {
    local damga dosya csv
    damga=$(date '+%Y%m%d_%H%M%S')
    dosya="$RAPOR_DIZINI/rapor_$damga.txt"
    csv="$RAPOR_DIZINI/rapor.csv"

    tum_testleri_calistir > "$dosya" 2>&1

    if [[ ! -f "$csv" ]]; then
        echo "tarih,ping_basarili,ping_basarisiz,dns_basarili,dns_basarisiz,port_acik,port_kapali" >> "$csv"
    fi
    echo "$(date '+%Y-%m-%d %H:%M:%S'),$PING_BASARILI,$PING_BASARISIZ,$DNS_BASARILI,$DNS_BASARISIZ,$PORT_ACIK,$PORT_KAPALI" >> "$csv"

    cat "$dosya"
    echo
    echo "Rapor kaydedildi: $dosya"
    echo "CSV kaydı        : $csv"
    log_yaz "BILGI" "Rapor oluşturuldu: $dosya"
}

#----------------------------------------------
#Cron (otomatik rapor)
#----------------------------------------------

#Raporu ayar dosyasındaki aralıkla crontab'a ekler.
cron_ekle() {
    local aralik="${CRON_ARALIK:-30}"
    local betik="$PROJE_DIZINI/AgTanilama.sh"
    local satir

    if ! command -v crontab >/dev/null 2>> "$HATA_DOSYASI"; then
        hata_yaz "crontab bulunamadı. Kurmak için: sudo apt install cron"
        return 1
    fi
    if ! [[ "$aralik" =~ ^[0-9]{1,2}$ ]] || (( 10#$aralik < 1 || 10#$aralik > 59 )); then
        hata_yaz "Geçersiz CRON_ARALIK değeri: '$aralik' (1-59 olmalı)"
        return 1
    fi

    satir="*/$aralik * * * * $betik --rapor >> $LOG_DIZINI/cron.log 2>&1"
    if { crontab -l 2>/dev/null | grep -vF "$betik"; echo "$satir"; } | crontab -; then
        echo "Cron görevi eklendi: her $aralik dakikada bir rapor üretilecek."
        log_yaz "BILGI" "Cron görevi eklendi (aralık: $aralik dk)."
        return 0
    fi
    hata_yaz "Cron görevi eklenemedi."
    return 1
}

#Crontab'daki Ağ Tanılama görevini siler.
cron_kaldir() {
    local betik="$PROJE_DIZINI/AgTanilama.sh"

    if ! command -v crontab >/dev/null 2>> "$HATA_DOSYASI"; then
        hata_yaz "crontab bulunamadı. Kurmak için: sudo apt install cron"
        return 1
    fi
    if ! crontab -l 2>/dev/null | grep -qF "$betik"; then
        echo "Zamanlanmış görev zaten yok."
        return 0
    fi
    crontab -l 2>/dev/null | grep -vF "$betik" | crontab -
    echo "Cron görevi kaldırıldı."
    log_yaz "BILGI" "Cron görevi kaldırıldı."
}

#Mevcut cron görevini gösterir.
cron_goster() {
    local betik="$PROJE_DIZINI/AgTanilama.sh"
    if command -v crontab >/dev/null 2>&1; then
        crontab -l 2>/dev/null | grep -F "$betik" || echo "Zamanlanmış görev yok."
    else
        hata_yaz "crontab bulunamadı. Kurmak için: sudo apt install cron"
        return 1
    fi
}

#----------------------------------------------
#Ortak işlem fonksiyonu (CLI, TUI ve GUI burayı kullanır)
#Aynı işi yapan kod üç kez yazılmaz.
#----------------------------------------------

islem_calistir() {
    case "$1" in
        bilgi)       ag_bilgisi_goster ;;
        ping-liste)  echo "=== Ping Testleri ==="; ping_listesi_calistir ;;
        dns-liste)   echo "=== DNS Testleri ==="; dns_listesi_calistir ;;
        port-liste)  echo "=== Port Testleri ==="; port_listesi_calistir ;;
        dinlenen)    echo "=== Dinlenen Portlar ==="; dinlenen_portlari_goster ;;
        tam)         tum_testleri_calistir ;;
        analiz)      analiz_yap ;;
        rapor)       rapor_olustur ;;
        cron-ekle)   cron_ekle ;;
        cron-kaldir) cron_kaldir ;;
        cron-goster) cron_goster ;;
        *)           hata_yaz "Bilinmeyen işlem: $1"; return 1 ;;
    esac
}

#----------------------------------------------
#TUI (whiptail)
#----------------------------------------------

#Verilen fonksiyonun çıktısını kaydırılabilir kutuda gösterir.
tui_goster() {
    local baslik="$1"
    local gecici
    shift
    gecici=$(mktemp)
    "$@" > "$gecici" 2>&1
    whiptail --title "$baslik" --scrolltext --textbox "$gecici" 24 78
    rm -f "$gecici"
}

#Kullanıcıdan metin girişi alır. Parametreler: başlık, soru, varsayılan
tui_sor() {
    whiptail --title "$1" --inputbox "$2" 10 60 "$3" 3>&1 1>&2 2>&3
}

tui_menu() {
    local secim hedef port


    while true; do
        secim=$(whiptail --title "Ağ Tanılama Aracı" \
            --menu "Bir işlem seçin" 23 70 13 \
            1 "Ağ bilgisi (IP, ağ geçidi, DNS)" \
            2 "Ping testleri (liste)" \
            3 "DNS testleri (liste)" \
            4 "Port testleri (liste)" \
            5 "Dinlenen portlar" \
            6 "Tek hedefe ping" \
            7 "Tek alan adı DNS testi" \
            8 "Tek hedef port testi" \
            9 "Rapor oluştur" \
            10 "Cron görevi ekle" \
            11 "Cron görevi kaldır" \
            12 "Sağlık puanı ve güvenlik analizi" \
            0 "Çıkış" 3>&1 1>&2 2>&3) || break

        case "$secim" in
            1) tui_goster "Ağ Bilgisi" islem_calistir bilgi ;;
            2) tui_goster "Ping Testleri" islem_calistir ping-liste ;;
            3) tui_goster "DNS Testleri" islem_calistir dns-liste ;;
            4) tui_goster "Port Testleri" islem_calistir port-liste ;;
            5) tui_goster "Dinlenen Portlar" islem_calistir dinlenen ;;
            6)
                hedef=$(tui_sor "Ping" "Hedef (IP veya alan adı):" "8.8.8.8") || continue
                tui_goster "Ping" ping_sonucu_yaz "$hedef"
                ;;
            7)
                hedef=$(tui_sor "DNS" "Alan adı:" "github.com") || continue
                tui_goster "DNS" dns_sonucu_yaz "$hedef"
                ;;
            8)
                hedef=$(tui_sor "Port" "Hedef (IP veya alan adı):" "github.com") || continue
                port=$(tui_sor "Port" "Port numarası:" "443") || continue
                tui_goster "Port" port_sonucu_yaz "$hedef" "$port"
                ;;
            9) tui_goster "Rapor" islem_calistir rapor ;;
            10) tui_goster "Cron" islem_calistir cron-ekle ;;
            11) tui_goster "Cron" islem_calistir cron-kaldir ;;
            12) tui_goster "Sağlık ve Güvenlik Analizi" islem_calistir analiz ;;
            0) break ;;
        esac
    done
}

#----------------------------------------------
#GUI (Zenity)
#----------------------------------------------

#Verilen fonksiyonun çıktısını pencerede gösterir.

#Kullanıcıdan metin girişi alır. Parametreler: başlık, soru, varsayılan
#Verilen zenity penceresini acar, ekranin ortasina tasir ve kapanmasini bekler.
gui_pencere() {
    local pid id sw sh pw ph

    zenity "$@" &
    pid=$!

    if command -v xdotool >/dev/null 2>&1 && [[ -n "$DISPLAY" ]]; then
        for _ in 1 2 3 4 5 6 7 8; do
            sleep 0.15
            id=$(xdotool search --onlyvisible --pid "$pid" 2>/dev/null | head -n 1)
            [[ -n "$id" ]] && break
        done
        if [[ -n "$id" ]]; then
            read -r sw sh < <(xdotool getdisplaygeometry)
            pw=$(xdotool getwindowgeometry "$id" | awk -F'[ x]' '/Geometry/ {print $4}')
            ph=$(xdotool getwindowgeometry "$id" | awk -F'[ x]' '/Geometry/ {print $5}')
            xdotool windowmove "$id" $(( (sw - pw) / 2 )) $(( (sh - ph) / 2 ))
        fi
    fi
    wait "$pid"
}

#Metni zenity icin guvenli hale getirip sonuclari renklendirir (sed ile).
gui_renklendir() {
    sed -e 's/&/\&amp;/g' -e 's/</\&lt;/g' -e 's/>/\&gt;/g' \
        -e 's#\[\(BASARILI\|ACIK\)\]#<span foreground="\#1b7f2a" font_weight="bold">[\1]</span>#' \
        -e 's#\[\(BASARISIZ\|KAPALI\|GECERSIZ\)\]#<span foreground="\#c62828" font_weight="bold">[\1]</span>#'
}

#Verilen fonksiyonun ciktisini gosterir. Kisa cikti kucuk renkli kutuda, uzun cikti
#satir sayisina gore boyutlanan pencerede acilir.
gui_goster() {
    local baslik="$1"
    local gecici satir_sayisi yukseklik
    shift
    gecici=$(mktemp)
    "$@" > "$gecici" 2>&1
    satir_sayisi=$(wc -l < "$gecici")

    if (( satir_sayisi <= 4 )); then
        gui_pencere --info --title="$baslik" --no-wrap --width=340 \
            --text="$(gui_renklendir < "$gecici")"
    else
        yukseklik=$(( satir_sayisi * 22 + 140 ))
        (( yukseklik > 560 )) && yukseklik=560
        gui_pencere --text-info --title="$baslik" --filename="$gecici" \
            --width=720 --height="$yukseklik"
    fi
    rm -f "$gecici"
}

gui_sor() {
    zenity --entry --title="$1" --text="$2" --entry-text="$3" --width=340
}


#----------------------------------------------
#Ayarlar, yardım ve ana akış
#----------------------------------------------

#----------------------------------------------
#Ağ sağlık puanı ve güvenlik analizi (projeye özgü ek özellik)
#----------------------------------------------

PUAN_DOSYASI="$RAPOR_DIZINI/puan_gecmisi.csv"
PUAN=0
GW_VAR=0

#Dışarıya açık olması tehlikeli sayılan portlar
declare -A RISKLI_PORTLAR=(
    [21]="FTP (şifresiz dosya aktarımı)"
    [23]="Telnet (şifresiz uzak erişim)"
    [25]="SMTP (açık posta sunucusu)"
    [110]="POP3 (şifresiz posta)"
    [139]="NetBIOS (Windows paylaşımı)"
    [445]="SMB (Windows paylaşımı)"
    [3306]="MySQL (veritabanı)"
    [3389]="RDP (uzak masaüstü)"
    [5900]="VNC (uzak masaüstü)"
)

#Başarılı ve başarısız sayısından yüzde hesaplar.
yuzde_hesapla() {
    local toplam=$(( $1 + $2 ))
    if (( toplam == 0 )); then
        echo 0
    else
        echo $(( $1 * 100 / toplam ))
    fi
}

#Tüm testleri sessizce çalıştırıp 100 üzerinden puan üretir.
saglik_puani_hesapla() {
    local gw_puan=0 ping_oran dns_oran port_oran

    ping_listesi_calistir >/dev/null 2>&1
    dns_listesi_calistir >/dev/null 2>&1
    port_listesi_calistir >/dev/null 2>&1
    if gateway_bilgisi >/dev/null 2>&1; then
        GW_VAR=1
        gw_puan=20
    else
        GW_VAR=0
    fi

    ping_oran=$(yuzde_hesapla "$PING_BASARILI" "$PING_BASARISIZ")
    dns_oran=$(yuzde_hesapla "$DNS_BASARILI" "$DNS_BASARISIZ")
    port_oran=$(yuzde_hesapla "$PORT_ACIK" "$PORT_KAPALI")

    PUAN=$(( ping_oran * 30 / 100 + dns_oran * 30 / 100 + port_oran * 20 / 100 + gw_puan ))
}

#Puanı kaydeder ve bir önceki ölçümle karşılaştırır.
puan_gecmisi_yaz() {
    local onceki="" fark

    if [[ -f "$PUAN_DOSYASI" ]]; then
        onceki=$(tail -n 1 "$PUAN_DOSYASI" | cut -d, -f2)
    fi
    echo "$(date '+%Y-%m-%d %H:%M:%S'),$PUAN" >> "$PUAN_DOSYASI"

    if [[ "$onceki" =~ ^[0-9]+$ ]]; then
        fark=$(( PUAN - onceki ))
        if (( fark > 0 )); then
            echo " Önceki ölçüme göre: +$fark puan (iyileşme)"
        elif (( fark < 0 )); then
            echo " Önceki ölçüme göre: $fark puan (kötüleşme)"
        else
            echo " Önceki ölçümle aynı."
        fi
    else
        echo " İlk ölçüm kaydedildi."
    fi
}

#Başarısız testlere göre öneri yazar.
onerileri_yaz() {
    local sayac=0

    if (( GW_VAR == 0 )); then
        echo " - Ağ geçidi yok: kablo/Wi-Fi bağlantısını ve sanal makine ağ ayarını (NAT) kontrol edin."
        ((sayac++))
    fi
    if (( DNS_BASARISIZ > 0 )); then
        echo " - DNS sorunu: /etc/resolv.conf içindeki DNS sunucularını kontrol edin."
        ((sayac++))
    fi
    if (( PING_BASARISIZ > 0 )); then
        echo " - Bazı hedefler ping'e yanıt vermedi: internet bağlantısını veya hedefin ICMP engelini kontrol edin."
        ((sayac++))
    fi
    if (( PORT_KAPALI > 0 )); then
        echo " - Bazı portlara bağlanılamadı: güvenlik duvarını veya hedef servisi kontrol edin."
        ((sayac++))
    fi
    if (( sayac == 0 )); then
        echo " - Sorun bulunmadı, öneri yok."
    fi
}

#Dışarıya açık dinlenen portları tarar, riskli olanları uyarır.
riskli_port_analizi() {
    local tur adres port adres_host
    local disa_acik=0 riskli=0
    local -A gorulen=()

    while read -r tur adres; do
        port="${adres##*:}"
        adres_host="${adres%:*}"
        [[ "$port" =~ ^[0-9]+$ ]] || continue
        #Sadece bu bilgisayardan erişilebilen (loopback) portlar güvenli sayılır.
        [[ "$adres_host" == 127.* || "$adres_host" == "[::1]" ]] && continue
        [[ -n "${gorulen[$tur:$port]}" ]] && continue
        gorulen[$tur:$port]=1
        ((disa_acik++))
        if [[ -n "${RISKLI_PORTLAR[$port]}" ]]; then
            echo " [UYARI] $port/$tur dışarıya açık: ${RISKLI_PORTLAR[$port]}"
            ((riskli++))
        fi
    done < <(ss -H -lntu 2>> "$HATA_DOSYASI" | awk '{print $1, $5}')

    echo " Dışarıya açık dinlenen port sayısı: $disa_acik"
    if (( riskli == 0 )); then
        echo " [TEMIZ] Bilinen riskli bir port dışarıya açık değil."
    fi
    log_yaz "BILGI" "Riskli port analizi yapıldı. Dışa açık=$disa_acik Riskli=$riskli"
}

#Puan, öneri ve güvenlik analizini birlikte gösterir.
analiz_yap() {
    local durum

    echo "=== AĞ SAĞLIK PUANI VE GÜVENLİK ANALİZİ ==="
    echo " (Testler çalışıyor, birkaç saniye sürebilir)"
    saglik_puani_hesapla

    if (( PUAN >= 85 )); then
        durum="ÇOK İYİ"
    elif (( PUAN >= 60 )); then
        durum="ORTA"
    else
        durum="SORUNLU"
    fi

    echo " Puan: $PUAN / 100  ->  $durum"
    puan_gecmisi_yaz
    echo
    echo "=== ÖNERİLER ==="
    onerileri_yaz
    echo
    echo "=== DIŞARIYA AÇIK PORTLAR ==="
    riskli_port_analizi

    log_yaz "BILGI" "Sağlık puanı: $PUAN ($durum)"
    if (( PUAN < 70 )) && [[ -n "$DISPLAY" ]] && command -v notify-send >/dev/null 2>&1; then
        notify-send "Ağ Tanılama Aracı" "Ağ sağlık puanı düşük: $PUAN / 100"
    fi
}

ayarlari_goster() {
    local hedef

    echo "Ayar dosyası : $AYAR_DOSYASI"
    echo "Log dosyası  : $LOG_DOSYASI"
    echo "Hata logu    : $HATA_DOSYASI"
    echo "Rapor dizini : $RAPOR_DIZINI"
    echo "Ping sayısı  : $PING_SAYISI"
    echo "Zaman aşımı  : $ZAMAN_ASIMI sn"
    echo "Cron aralığı : $CRON_ARALIK dk"
    echo
    echo "Ping hedefleri:"
    for hedef in "${PING_HEDEFLERI[@]}"; do
        echo " - $hedef"
    done
    echo "DNS hedefleri:"
    for hedef in "${DNS_HEDEFLERI[@]}"; do
        echo " - $hedef"
    done
    echo "Port hedefleri:"
    for hedef in "${PORT_HEDEFLERI[@]}"; do
        echo " - $hedef"
    done
    log_yaz "BILGI" "Ayarlar görüntülendi."
}

#Seçilen arayüz programı kurulu mu?
ekran_araci_kontrol() {
    if ! command -v "$1" >/dev/null 2>> "$HATA_DOSYASI"; then
        hata_yaz "$1 kurulu değil. Kurmak için: sudo apt install $1"
        return 1
    fi
}

yardim_goster() {
    cat << YARDIM
Linux Ağ Tanılama Aracı $SURUM

Kullanım: ./AgTanilama.sh PARAMETRE

Arayüzler:
  --gui                  Grafik arayüzü (Zenity) açar
  --tui                  Terminal menüsünü (whiptail) açar

Testler (arayüzsüz, CLI):
  --bilgi                IP, ağ geçidi ve DNS bilgilerini gösterir
  --ping HEDEF           Verilen hedefe ping atar
  --ping-liste           Ayar dosyasındaki tüm hedeflere ping atar
  --dns ALANADI          Alan adının IP adresine çözülüp çözülmediğini denetler
  --dns-liste            Ayar dosyasındaki tüm alan adlarını çözer
  --port HEDEF PORT      Hedefin portuna bağlanmayı dener
  --port-liste           Ayar dosyasındaki tüm hedef:port kayıtlarını test eder
  --portlar              Dinlenen portları ve programları listeler
  --tam                  Tüm testleri çalıştırır (ekrana yazar)
  --analiz              Sağlık puanı, öneriler ve riskli port analizi
  --rapor                Tüm testleri çalıştırıp rapor ve CSV kaydı üretir

Zamanlama:
  --cron-ekle            Raporu crontab'a ekler
  --cron-kaldir          Rapor görevini crontab'dan siler
  --cron-goster          Mevcut cron görevini gösterir

Diğer:
  --kontrol              Gerekli programların kurulu olup olmadığını denetler
  --dogrula HEDEF PORT   Hedef ve port değerinin geçerli olup olmadığını denetler
  --ayarlar              Okunan ayarları gösterir
  --surum                Sürüm bilgisini gösterir
  --yardim               Bu yardım metnini gösterir
YARDIM
}

gui_menu() {
    local secim hedef port
    local baslik
    baslik="<span foreground='#ffd54f' size='x-large' weight='bold'>Ağ Tanılama Aracı</span>"$'\n'"<span foreground='#81c784'>Bir işlem seçin</span>"

    if [[ -z "${DISPLAY}${WAYLAND_DISPLAY}" ]]; then
        hata_yaz "Grafik ortam bulunamadı. Masaüstü oturumundaki terminalden çalıştırın."
        return 1
    fi

    #Koyu tema. Beğenmezsen bu satırı sil.
    export GTK_THEME=Adwaita:dark

    while true; do
        secim=$(zenity --list --title="Ağ Tanılama Aracı" \
            --text="$baslik" --column="İşlem" --hide-header \
            "Ağ bilgisi" "Ping testleri" "DNS testleri" "Port testleri" \
            "Dinlenen portlar" "Tek hedefe ping" "Tek alan adı DNS testi" \
            "Tek hedef port testi" "Rapor oluştur" "Cron görevi ekle" \
            "Cron görevi kaldır" "Sağlık puanı ve güvenlik analizi" "Çıkış" \
            --width=420 --height=560) || break

        case "$secim" in
            "Ağ bilgisi") gui_goster "Ağ Bilgisi" islem_calistir bilgi ;;
            "Ping testleri") gui_goster "Ping Testleri" islem_calistir ping-liste ;;
            "DNS testleri") gui_goster "DNS Testleri" islem_calistir dns-liste ;;
            "Port testleri") gui_goster "Port Testleri" islem_calistir port-liste ;;
            "Dinlenen portlar") gui_goster "Dinlenen Portlar" islem_calistir dinlenen ;;
            "Tek hedefe ping")
                hedef=$(gui_sor "Ping" "Hedef (IP veya alan adı):" "8.8.8.8") || continue
                gui_goster "Ping" ping_sonucu_yaz "$hedef"
                ;;
            "Tek alan adı DNS testi")
                hedef=$(gui_sor "DNS" "Alan adı:" "github.com") || continue
                gui_goster "DNS" dns_sonucu_yaz "$hedef"
                ;;
            "Tek hedef port testi")
                hedef=$(gui_sor "Port" "Hedef (IP veya alan adı):" "github.com") || continue
                port=$(gui_sor "Port" "Port numarası:" "443") || continue
                gui_goster "Port" port_sonucu_yaz "$hedef" "$port"
                ;;
            "Rapor oluştur") gui_goster "Rapor" islem_calistir rapor ;;
            "Cron görevi ekle") gui_goster "Cron" islem_calistir cron-ekle ;;
            "Cron görevi kaldır") gui_goster "Cron" islem_calistir cron-kaldir ;;
            "Sağlık puanı ve güvenlik analizi") gui_goster "Sağlık ve Güvenlik Analizi" islem_calistir analiz ;;
            "Çıkış") break ;;
        esac
    done
}

ana() {
    #Yardım, sürüm ve ayar dışındaki işlemlerden önce bağımlılıklar denetlenir.
    case "$1" in
        --yardim|-h|""|--surum|--kontrol|--ayarlar) ;;
        *) bagimlilik_kontrol || return 1 ;;
    esac

    case "$1" in
        --gui)
            ekran_araci_kontrol zenity && gui_menu
            ;;
        --tui)
            ekran_araci_kontrol whiptail && tui_menu
            ;;
        --bilgi)       islem_calistir bilgi ;;
        --ping-liste)  islem_calistir ping-liste ;;
        --dns-liste)   islem_calistir dns-liste ;;
        --port-liste)  islem_calistir port-liste ;;
        --portlar)     islem_calistir dinlenen ;;
        --tam)         islem_calistir tam ;;
        --analiz)      islem_calistir analiz ;;
        --rapor)       islem_calistir rapor ;;
        --cron-ekle)   islem_calistir cron-ekle ;;
        --cron-kaldir) islem_calistir cron-kaldir ;;
        --cron-goster) islem_calistir cron-goster ;;
        --ping)
            if [[ -z "$2" ]]; then
                hata_yaz "--ping için bir hedef verilmeli. Örnek: --ping 8.8.8.8"
                return 1
            fi
            ping_sonucu_yaz "$2"
            ;;
        --dns)
            if [[ -z "$2" ]]; then
                hata_yaz "--dns için alan adı verilmeli. Örnek: --dns pardus.org.tr"
                return 1
            fi
            dns_sonucu_yaz "$2"
            ;;
        --port)
            if [[ -z "$2" || -z "$3" ]]; then
                hata_yaz "--port için hedef ve port verilmeli. Örnek: --port github.com 443"
                return 1
            fi
            port_sonucu_yaz "$2" "$3"
            ;;
        --kontrol)
            bagimlilik_kontrol && echo "Tüm gerekli programlar kurulu."
            ;;
        --dogrula)
            if ! host_gecerli_mi "$2"; then
                hata_yaz "Geçersiz hedef: '$2'"
                return 1
            fi
            if ! port_gecerli_mi "$3"; then
                hata_yaz "Geçersiz port: '$3'"
                return 1
            fi
            echo "Hedef ($2) ve port ($3) geçerli."
            ;;
        --ayarlar)
            ayarlari_goster
            ;;
        --surum)
            echo "Ağ Tanılama Aracı $SURUM"
            ;;
        --yardim|-h|"")
            yardim_goster
            ;;
        *)
            hata_yaz "Bilinmeyen parametre: $1"
            yardim_goster
            return 1
            ;;
    esac
}

#Betik doğrudan çalıştırılınca ana akış başlar; source ile yüklenince başlamaz.
if [[ "${BASH_SOURCE[0]}" == "$0" ]]; then
    ana "$@"
    exit $?
fi
