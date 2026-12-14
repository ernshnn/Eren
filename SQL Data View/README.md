# SQL Data View

WinCC'nin kullandığı Microsoft SQL Server tablolarını tarayıcıda **salt okunur** olarak gösterir.

## Kurulum gerekmez
Yalnızca Windows'ta hazır gelen bileşenleri kullanır:
- Windows PowerShell 5.1
- .NET Framework 4.5 veya üstü (SqlClient, HttpListener)

## Çalıştırma
1. `SQL Data View` klasörünü istediğiniz yere kopyalayın (ör. `D:\SQL Data View`).
2. `start.bat` dosyasına çift tıklayın. Tarayıcı `http://localhost:8090/` adresinde açılır.
3. Durdurmak için siyah pencereyi kapatın (veya Ctrl+C).

Port doluysa: `powershell -ExecutionPolicy Bypass -File server.ps1 -Port 8091`

## Kullanım
1. **Bağlantı**: ad, sunucu (WinCC için genellikle `.\WINCC` veya `BILGISAYARADI\WINCC`) ve kimlik doğrulamayı girin → **Bağlantıyı test et** → **Kaydet**.
   - *Windows kimlik doğrulaması*: `start.bat`'ı çalıştıran Windows kullanıcısıyla bağlanır.
   - *SQL Server kullanıcısı*: şifre `config.json` içinde Windows DPAPI ile şifreli saklanır; yalnızca aynı Windows kullanıcısı çözebilir.
2. **Veritabanı** seçin. WinCC proje veritabanları `CC_` ile başlar (sonu `R` olan runtime veritabanıdır).
3. **Tablolar** listesinden kutucukla tablo seçin. Seçimler bağlantıyla birlikte kaydedilir ve üstte sekme olarak görünür.
4. **Tablo oku**: seçili tablonun bütün satırlarını getirir. 200.000 satırdan büyük tablolarda onay sorar.
5. **Canlı**: tabloyu her N saniyede yeniden okur; değişen hücreler sarı ile işaretlenir.
6. Sonuçlarda arama, sütun başlığına tıklayarak sıralama, sayfalama ve **CSV indir** (Excel için `;` ayraçlı) vardır.

## Salt okunur olma garantileri
- Sunucu tarafında yalnızca sabit `SELECT` sorguları vardır; tarayıcıdan serbest SQL gönderilemez.
- Okunacak tablo önce `sys.objects` içinde parametreli sorguyla doğrulanır, adı köşeli parantezle güvenli biçimde yazılır.
- Bağlantı `ApplicationIntent=ReadOnly` ile açılır.
- Okumalar `READ UNCOMMITTED` ile yapılır: WinCC runtime'ın yazdığı tablolar kilitlenmez (karşılığında o anda yazılmakta olan veriyi görebilirsiniz).
- Uygulama yalnızca `localhost` üzerinden erişilebilir; başka web sitelerinin bu API'yi çağırması engellenir.
- En sıkı güvenlik için SQL Server'da yalnızca `db_datareader` yetkisi olan bir kullanıcı açıp onunla bağlanmanız önerilir.

## Notlar
- WinCC arşiv tablolarındaki sıkıştırılmış ikili (`varbinary`/`image`) veriler ilk 32 bayt hex olarak gösterilir.
- Çok büyük tablolar tarayıcı belleğini zorlayabilir; tablo listesindeki satır sayısına bakarak okuyun.

## Dosyalar
| Dosya | Görev |
|---|---|
| `start.bat` | Uygulamayı başlatır |
| `server.ps1` | Yerel web sunucusu + SQL okuma |
| `web/` | Tarayıcı arayüzü |
| `config.json` | Kayıtlı bağlantılar (ilk kayıtta oluşur, repoya eklenmez) |
