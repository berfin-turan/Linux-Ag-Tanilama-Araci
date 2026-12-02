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
