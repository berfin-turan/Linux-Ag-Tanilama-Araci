#!/bin/bash
#----------------------------------------------
#Linux Ağ Tanılama Aracı
#----------------------------------------------

SURUM="0.1"
PROJE_DIZINI="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"

#Dışarıdan AG_TANILAMA_AYAR ortam değişkeni verilmişse o kullanılır. Verilmemişse varsayılan ayarlar.conf seçilir.
AYAR_DOSYASI="${AG_TANILAMA_AYAR:-$PROJE_DIZINI/ayarlar.conf}"

#Varsayılan değerler
LOG_DIZINI="$PROJE_DIZINI/logs"
RAPOR_DIZINI="$PROJE_DIZINI/reports"
PING_HEDEFLERI=("1.1.1.1")
DNS_HEDEFLERI=("pardus.org.tr")
PORT_HEDEFLERI=("pardus.org.tr:443")
PING_SAYISI=2
ZAMAN_ASIMI=3

#-----Ayarlar dosyasını okuma-----
if [[ -f "$AYAR_DOSYASI" ]]; then
   #shellcheck source=/dev/null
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

#Hatayı hem ekrana hem log dosyasına yazar
hata_yaz() {
     echo "HATA: $*" >&2
     echo "[$(date '+%Y-%m-%d %H:%M:%S')] $*" >> "$HATA_DOSYASI"
     log_yaz "HATA" "$*"
}

#----------------------------------------
#Kontrol fonksiyonları
#----------------------------------------

#Betiğin ihtiyaç duyduğu programlar
GEREKLI_ARACLAR=("ip" "ping" "nc" "host" "ss" "awk" "grep" "sed")

#Gerekli programlar kurulu mu?Eksik varsa 1 döndürür.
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

#Betik root olarak mı çalışıyor?(EUID 0 ise root)
root_mu() {
    (( EUID == 0 ))
}

#Yetki gerektiren işlemlerden önce çağırılır.
yetki_uyarisi() {
    if ! root_mu; then
        echo "UYARI: Root yetkisi yok, bazı bilgiler (program adları) eksik görünebilir." >&2
        echo "Tam sonuç için: sudo ./AgTanilama.sh ..." >&2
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

#Dört bölümlü IPv4 adresi mi?Her bölüm 0-255 arasında olmalı.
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

#Arayüzleri ve IPv4 adreslerini listeler(loopback hariç)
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

#Tek bir hedefe ping atar.Başarılıysa 0, değilse 1, hatalı girdide 2 döndürür.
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

#Ping sonuçlarının sayaçları(özet raporda kullanılacak)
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
    log_yaz "BILGI" "Ping listesi tamamlandı. Başarılı=$PING_BASARILI Başarısız:$PING_BASARISIZ"
}

#Alan adını çözer, bulunan IPv4 adreslerini yazdırır.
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

#DNS sonucunu ekrana yazdırır,dns_coz'un çıkış kodunu korur.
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

# DNS sonuçlarının sayaçları
DNS_BASARILI=0
DNS_BASARISIZ=0

# Ayar dosyasındaki tüm alan adlarını sırayla çözer.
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
    echo " Başarılı: $DNS_BASARILI Başarısız: $DNS_BASARISIZ"
    log_yaz "BILGI" "DNS listesi tamamlandı. Başarılı=$DNS_BASARILI Başarısız=$DNS_BASARISIZ"
}

#Hedefin portuna TCP bağlantısı dener.
#Açıksa0, kapalı/erişilemezse 1, hatalı girdide 2 döndürür.
port_dene() {
    local hedef="$1"
    local port="$2"
    if ! host_gecerli_mi "$hedef"; then
        hata_yaz "Port test için geçersiz hedef: '$hedef'"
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
        0) echo " [ACIK]     $hedef:$port" ;;
        1) echo " [KAPALI]   $hedef:$port" ;;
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
    echo " Açık: $PORT_ACIK Kapalı/Erişilemeyen: $PORT_KAPALI"
    log_yaz "BILGI" "Port listesi tamamlandı. Acık=$PORT_ACIK Kapali=$PORT_KAPALI"
}

#---------------------------------------
#Bilgi fonksiyonları
#---------------------------------------

ayarlari_goster() {
    local hedef

    echo "Ayar dosyası : $AYAR_DOSYASI"
    echo "Log dosyası  : $LOG_DOSYASI"
    echo "Rapor dizini : $RAPOR_DIZINI"
    echo "Ping sayısı  : $PING_SAYISI"
    echo "Zaman aşımı  : $ZAMAN_ASIMI sn"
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

yardim_goster() {
    cat << YARDIM
Linux Ağ Tanılama Aracı $SURUM

Kullanım: ./AgTanilama.sh PARAMETRE

Parametreler:
  --port-liste           Ayar dosyasındaki tüm hedef:port kayıtlarını test eder.
  --port HEDEF PORT      Hedefin portuna bağlanmayı dener.
  --dns-liste            Ayar dosyasındaki tüm alan adlarını çözer.
  --dns ALANADI          Alan adının IP adresine çözülüp çözülmediğini denetler
  --ping-liste           Ayar dosyasındaki tüm hedeflere ping atar.
  --ping HEDEF           Verilen hedefe ping atar.
  --bilgi                IP, ağ geçidi ve DNS bilgilerini gösterir.
  --kontrol              Gerekli programların kurulu olup olmadığını denetler.
  --dogrula HEDEF PORT   Hedef ve port değerinin geçerli olup olmadığını denetler.
  --ayarlar              Okunan ayarları gösterir.
  --surum                Sürüm bilgisini gösterir.
  --yardim               Bu yardım metnini gösterir.
YARDIM
}

#-------------------------------------------
#Ana akış
#-------------------------------------------

ana() {
    case "$1" in
        --ping-liste)
            echo "=== Ping Testleri ==="
            ping_listesi_calistir
            ;;
        --dns-liste)
            echo "=== DNS Testleri ==="
            dns_listesi_calistir
            ;;
        --port-liste)
            echo "=== Port Testleri ==="
            port_listesi_calistir
            ;;
        --port)
            if [[ -z "$2" || -z "$3" ]]; then
                hata_yaz "--port için hedef ve port verilmeli. Örnek: --port github.com 443"
                return 1
            fi
            port_sonucu_yaz "$2" "$3"
            ;;
        --dns)
            if [[ -z "$2" ]]; then
                hata_yaz "--dns için alan adı verilmeli. Örnek --dns pardus.org.tr"
                return 1
            fi
            dns_sonucu_yaz "$2"
            ;;
        --ping)
            if [[ -z "$2" ]]; then
                hata_yaz "--ping için bir hedef verilmeli. Örnek: --ping 8.8.8.8"
                return 1
            fi
            ping_sonucu_yaz "$2"
            ;;
        --bilgi)
            ag_bilgisi_goster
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

ana "$@"
exit $?
