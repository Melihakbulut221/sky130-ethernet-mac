# Ethernet SRAM kullanır mı, gerek duyar mı?

Kısa cevap: **Protokol SRAM istemez, ama gerçek Ethernet çiplerinin neredeyse hepsinde SRAM vardır.**
Ne kadar gerektiği çipin ne iş yaptığına bağlıdır.

## Neden protokolün kendisi istemez

Ethernet çerçevesi baştan sona tek geçişte işlenebilir: önek (preamble), başlangıç baytı (SFD), veri,
ve sonda 4 baytlık CRC (FCS). Alıcı CRC'yi veri akarken hesaplar, çerçeve bitince tek bir karşılaştırma
yapar. Gönderici de aynı şekilde CRC'yi akarken üretir ve sona ekler. Bunların hiçbiri çerçeveyi bir
yerde saklamayı gerektirmez. Bu depodaki MAC bunun kanıtı: içinde tek bir SRAM makrosu yok, bütün
bellek 304 flip-flop (iki adet 16 girişli FIFO).

## Bellek nerede gerekir

| İhtiyaç | Neden | Tipik boyut | Bu çipte |
|---|---|---|---|
| Saat alanı geçişi | PHY'nin alış saati hattan çıkarılır, ana sistemin saatiyle ilişkisizdir | 8–32 bayt | 16 baytlık flip-flop FIFO (TX ve RX) |
| Hız uyumu | Ana sistem bir süre meşgul kalırsa gelen baytlar bir yerde beklemeli | 2–16 kB | Yok: ana sistem baytları hemen almalı |
| Sakla-ve-ilet (store and forward) | Bozuk çerçeveyi ana sisteme hiç göstermemek için çerçevenin tamamı CRC sonucu gelene kadar tutulur | En az 1 çerçeve (1518 bayt), genelde 4–64 kB | Yok: çerçeve akarken iletilir, hata son baytla bildirilir |
| Yeniden gönderme | Yarı çift yönlü (half duplex) çarpışmada çerçeve baştan gönderilir | 1 çerçeve | Yok: yalnızca tam çift yönlü |
| Anahtar (switch) paket tamponu | Aynı çıkışa iki port aynı anda gönderirse biri sırada bekler | Yüzlerce kB – GB | Yok (anahtar değil) |
| MAC adres tablosu | Anahtar hangi adresin hangi portta olduğunu öğrenir | 1k–100k+ giriş, SRAM ya da TCAM | Yok |
| Sayaçlar, VLAN tabloları, kuyruk durumları | İstatistik ve sınıflandırma | Birkaç kB | İki adet 8 bitlik sayaç (flip-flop) |

Yani bir **MAC** için SRAM bir zorunluluk değil, bir rahatlık: tamponsuz MAC, ana sistemin her baytı
zamanında almasını ve göndermesini şart koşar. 100 Mbit/s'de bu 80 ns'de bir bayttır. Bir işlemcinin
kesme gecikmesi bunun binlerce katı olabildiği için, işlemciye bağlanan gerçek MAC'ler (örneğin bir
mikrodenetleyicinin içindeki MAC) birkaç kB SRAM ya da DMA ile ana bellekte halka tampon kullanır.
Bir **anahtar** için ise SRAM kaçınılmazdır; alanın büyük kısmı bellektir.

## 130 nm'de sayılar

SKY130'da yüksek yoğunluklu standart hücre flip-flop'u yaklaşık 20–25 µm² yer tutar; 6T SRAM bit
hücresi yaklaşık 2 µm² civarındadır (çevre devreleri hariç). Küçük belleklerde çevre devresinin
(kod çözücü, okuma yükselteci, zamanlama) sabit maliyeti baskın olduğu için flip-flop daha ucuzdur;
kabaca 1 kbit'in üstünde SRAM kazanmaya başlar.

- Bu çipteki 304 bitlik FIFO: flip-flop doğru seçim.
- Tek çerçevelik sakla-ve-ilet tamponu (2 kB = 16 kbit): flip-flop ile yaklaşık 0,4 mm², bu çipin
  tamamından büyük. Burada SRAM makrosu gerekir.

Tam sakla-ve-ilet davranışı istenirse yapılacak iş bellidir: RX FIFO'sunun yerine 2 kB'lik çift
portlu bir SRAM makrosu ve "çerçeve tamam" işaretçisi koymak. Aynı klasördeki `sram_sky130`
projesinde üretilen makro türü bu iş için uygundur; bu çalışmada yapılmadı.
