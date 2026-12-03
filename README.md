## Linux Ağ Tanılama Aracı

BLM0365 Linux Araçları ve Kabuk Programlama dersi dönem projesi.

Bash ile yazılmış, Pardus üzerinde çalışabilen bir ağ tanılama aracıdır.
Proje geliştirilme aşamasındadır.

## Şu ana kadar yapılanlar:

-Ayar dosyasından hedef sunucu ve süre değerlerini okuma
-Tarih damgalı log kaydı
-Parametre ile çalıştırma
-IP adresi, ağ geçidi ve DNS bilgisini gösterme ('--bilgi')
-Port ve hedef doğrulama ('--dogrula')
-Bağımlılık kontrolü ('--kontrol')

cat > README.md << 'EOF'
#Linux Ağ Tanılama Aracı

BLM0365 Linux Araçları ve Kabuk Programlama dersi dönem projesi.

Bash ile yazılmış, Pardus üzerinde çalışabilen bir ağ tanılama aracıdır.
Proje geliştirilme aşamasındadır.

## Şu ana kadar yapılanlar:

-Ayar dosyasından hedef sunucu ve süre değerlerini okuma
-Tarih damgalı log kaydı
-Parametre ile çalıştırma ('--ayarlar', '--surum', '--yardim')


##Kullanım
./AgTanilama.sh --yardim
