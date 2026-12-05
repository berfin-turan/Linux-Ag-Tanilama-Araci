# Linux Ağ Tanılama Aracı

**BLM0365 Linux Araçları ve Kabuk Programlama** dersi dönem projesi.

Bash ile yazılmış, Pardus üzerinde çalışan bir ağ tanılama aracıdır.  
*Proje geliştirme aşamasındadır.*

## Şu Ana Kadar Yapılanlar

- Ayar dosyasından hedef sunucu ve süre değerlerini okuma
- Tarih damgalı log kaydı
- Parametre ile çalıştırma
- IP, ağ geçidi ve DNS bilgilerini gösterme (`--bilgi`)
- Port ve hedef doğrulama (`--dogrula`)
- Bağımlılık kontrolü (`--kontrol`)
- Tek hedefe ping testi (`--ping HEDEF`)
- Ayar dosyasındaki tüm hedeflere ping testi (`--ping-liste`)
- Tek alan adı için DNS çözümleme testi (`--dns ALANADI `)
- Ayar dosyasındaki tüm alan adları için DNS testi (`--dns-liste`)

## Kullanım

```bash
./AgTanilama.sh --yardim
