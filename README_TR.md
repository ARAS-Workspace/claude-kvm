<p align="center">
  <a href="https://github.com/ARAS-Workspace/claude-kvm">
    <img src="https://github.com/ARAS-Workspace/claude-kvm/raw/press-kit/press-kit/masters/claude-kvm-icon-animated.svg" alt="Claude KVM" width="180"/>
  </a>
</p>

<p align="center">
  <a href="README.md">🇺🇸</a>&nbsp;&nbsp;<a href="README_TR.md">🇹🇷</a>
</p>

<h1 align="center">Claude KVM</h1>

<p align="center"><em>Remote Access, Artificial Intelligence</em></p>

<p align="center">
  <a href="https://www.claude-kvm.ai">claude-kvm.ai</a>
</p>

Claude KVM, bir ajanın uzak masaüstünü VNC üzerinden görmesini ve kullanmasını sağlayan bir MCP sunucusudur: ekran görüntüsü, fare, klavye ve cihaz üzerinde metin algılama. Apple Silicon'lu macOS'ta çalışır ve macOS Ekran Paylaşımı dahil her VNC sunucusuna bağlanır.

## Yapı

| Parça                        | Görevi                                                                                                                              |
|------------------------------|-------------------------------------------------------------------------------------------------------------------------------------|
| `claude-kvm-daemon serve`    | Servis. Hedef başına tek VNC bağlantısı tutar ve oturumlar arasında paylaştırır.                                                    |
| `claude-kvm-daemon mcp`      | Tek bir oturumun MCP sunucusu; stdin ve stdout üzerinden konuşur. Servise yalnızca sizin açabildiğiniz bir Unix soketiyle bağlanır. |
| `claude-kvm` (bu npm paketi) | Başlatıcı: daemon'u bulur ve `claude-kvm-daemon mcp`'yi çalıştırır. Bağlantı tutmaz, kimlik bilgisi okumaz.                         |

Hedef, adlandırılmış bir **profildir**. Oturumlar kullanacakları profilin adını verir; host, kullanıcı adı ve parola hiçbir MCP yapılandırmasında yer almaz.

## Kurulum

Gereksinimler: Apple Silicon üzerinde macOS 15 ya da sonrası. Node.js 18 ya da sonrası yalnızca npm başlatıcısını kullanacaksanız gerekir.

```bash
brew install ARAS-Workspace/tap/claude-kvm-daemon
```

## Hazırlık

1. Bir profil oluşturun. Parola ekrana yansıtılmadan sorulur ve oturum anahtar zincirinizde tutulur.

   ```bash
   claude-kvm-daemon profile add ofis-mac --host 192.168.1.20 --username ben
   ```

2. Sınayın.

   ```bash
   claude-kvm-daemon profile test ofis-mac
   ```

3. Servisi kurun; bir oturum bağlandığında başlar, oturum kalmayınca çıkar.

   ```bash
   claude-kvm-daemon service install
   ```

   Servis yerel ağınızdaki bir makineye ilk kez ulaştığında macOS izin ister. İzin verilene kadar bağlantı yeniden denenir.

   Servisi bunun yerine bir uçbirimde çalıştırmak için bu adımı atlayın ve `claude-kvm-daemon serve` kullanın.

4. Sunucuyu MCP istemcinize profil adıyla ekleyin.

   ```json
   {
     "mcpServers": {
       "claude-kvm": {
         "command": "npx",
         "args": ["-y", "claude-kvm"],
         "env": { "CLAUDE_KVM_PROFILE": "ofis-mac" }
       }
     }
   }
   ```

   Node.js olmadan daemon'un kendisini gösterin: `"command": "/opt/homebrew/bin/claude-kvm-daemon"`, `"args": ["mcp"]`.

## Araçlar

| Araç | Amaç |
|---|---|
| `vnc_command` | Hedefte tek bir eylem. |
| `action_queue` | Sırayla en çok 20 eylem; ilk başarısız olanda durur. Yalnızca metin döndürür; bu yüzden `screenshot`, `cursor_crop` ve `detect_elements` dışındaki eylemleri alır. |
| `status` | Bağlantı durumu, ekran boyutu, hedefi kimin denetlediği. |
| `reconnect` | Şimdi yeniden bağlan; örneğin parola düzeltildikten sonra. |
| `take_control` | Fare ve klavyeyi başka bir oturumdan devral. |
| `configure` | Bu oturumun ekran görüntüsü boyutunu ve hedefin giriş zamanlamasını göster ya da değiştir. Zamanlama hedefe aittir, üzerindeki her oturum için geçerlidir ve değiştirmek her giriş gibi denetimi alır; `reset` varsayılanlara döndürür. |

`vnc_command` eylemleri:

| Tür | Eylemler |
|---|---|
| Ekran | `screenshot`, `cursor_crop`, `diff_check`, `set_baseline`, `detect_elements` |
| Fare | `mouse_click`, `mouse_double_click`, `mouse_move`, `hover`, `nudge`, `mouse_drag`, `scroll` |
| Klavye | `key_tap`, `key_combo`, `key_type`, `paste` |
| Diğer | `wait` |

Oturum başlarken sunucu ajana araçların birlikte nasıl kullanılacağını da söyler: eylemden önce ve sonra bakmasını, neyi size bırakacağını (reddedilen parola, Yerel Ağ izni, kilit ekranları) ve siz istemedikçe başka bir oturumdan denetimi almamasını.

Koordinatlar, oturumun ekranı ölçeklenmiş görünümündedir (değiştirilmedikçe uzun kenar 1280 piksel). `detect_elements` metni Mac'inizde Apple Vision ile okur; hiçbir görüntü dışarı çıkmaz. macOS hedefinde `paste` metni yazar, çünkü Apple'ın VNC sunucusu yapıştırılan panoyu kabul etmez. Daemon bir hedefin macOS olduğunu, Ekran Paylaşımı'nın yaptığı gibi kullanıcı adıyla oturum açılmasından anlar.

## Birden çok oturum, tek hedef

Profilleri aynı hedefi, yani aynı host, port ve kullanıcı adını gösteren oturumlar, tek profili de adlandırsalar birkaçını da, tek bağlantıyı paylaşır. Hepsi bakabilir; aynı anda yalnızca biri giriş gönderir. İlk giriş gönderen hedefi denetler, 30 saniye giriş göndermezse denetimi bırakır; `take_control` denetimi hemen, süren bir hareket varsa en geç on saniye sonra devralır. `diff_check`'in karşılaştırdığı, `set_baseline` ile belirlenen taban da hedefe aittir.

Servisin gönderdiklerini okumayı kesen oturum beş saniye sonra bırakılır; böylece öbürlerini bekletemez.

## Nasıl çalışır

Üç parça vardır ve her biri aynı programın bir komutudur.

**Servis** (`serve`), VNC sunucusuyla konuşan tek parçadır. Ev dizininizdeki bir Unix soketini dinler ve hedef başına tek bağlantı tutar. Bağlantıyı, bir profili isteyen ilk oturumla açar, herhangi bir oturum kullandığı sürece açık tutar ve son oturum ayrıldıktan 60 saniye sonra kapatır. Kopan bağlantı, bir oturum hedefi kullandığı sürece, bir saniyeden otuz saniyeye kadar artan aralıklarla yeniden denenir; yanıt vermeyi kesen hedef yaklaşık on üç saniyede fark edilir; bağlantıyı kabul edip susan ya da bir iletinin ortasında duran hedef ise profilin bağlanma süresi dolunca kopmuş sayılır. Reddedilen parola, siz düzeltene kadar yeniden denenmez.

Servisi çalıştırmanın iki yolu vardır ve ikisi eşittir: profiller, parolalar ve oturumlar ikisinde de aynı çalışır.

| | Kurulu (`service install`) | Uçbirimde (`serve`) |
|---|---|---|
| Başlar | Kendiliğinden, bir oturum bağlanınca | Siz çalıştırınca |
| Durur | Kendiliğinden, gerek kalmadıktan on saniye sonra | Ctrl-C ile |
| Uçbirim gerekir | Hayır | Evet, çalıştığı sürece |
| Günlük | `service log` | `--log` ile uçbirim |
| Yerel Ağ izni | Daemon için bir kez sorulur | Uçbiriminizin kendi izni |

**Oturumun MCP sunucusu** (`mcp`), MCP istemciniz tarafından oturum başına bir tane başlatılır ve standart girdi ile çıktısında MCP konuşur. Servisin soketine bağlanır, profili `CLAUDE_KVM_PROFILE` değişkeninden adlandırır ve araç çağrılarını çevirir. Ağla hiç konuşmaz, parola tutmaz. Servis yoksa onu aramayı sürdürür ve ajana nasıl başlatılacağını söyler.

**Profiller** (`profile`) sizindir ve servise bağlı değildir: servis kurulu olsun, uçbirimde çalışsın ya da hiç çalışmasın; profil oluşturabilir, değiştirebilir ve silebilirsiniz. Servis bir profili, bir oturum onu istediğinde okur.

## Komutlar

Her komut kendini `--help` ile de açıklar.

### `profile`: hedefler

Profil, bir hedefin ve ona nasıl davranılacağının adıdır. Ad 1 ile 64 arasında harf, rakam, `.`, `_` ya da `-` içerir ve `.` ya da `-` ile başlamaz.

```bash
claude-kvm-daemon profile add <ad> --host <host> [seçenekler]
claude-kvm-daemon profile set <ad> [seçenekler]
claude-kvm-daemon profile list
claude-kvm-daemon profile show <ad>
claude-kvm-daemon profile test <ad>
claude-kvm-daemon profile remove <ad>
```

| Komut | Ne yapar |
|---|---|
| `add` | Profili oluşturur, ardından parolayı ekrana yansıtmadan sorar ve oturum anahtar zincirinize kaydeder. |
| `set` | Verilen alanları değiştirir, gerisine dokunmaz. `--password` yeni parola sorar. |
| `list` | Profilleri ve hedeflerini listeler. |
| `show` | Bir profili gösterir. Parolanın kayıtlı olup olmadığını söyler, parolayı asla göstermez. |
| `test` | Bir kez bağlanır ve ekran boyutunu ya da neden bağlanamadığını bildirir. |
| `remove` | Profili ve parolasını siler. |

| `add` ve `set` seçeneği | Anlamı | Varsayılan | Aralık |
|---|---|---|---|
| `--host` | VNC sunucusunun adı ya da adresi | `add` için zorunlu | |
| `--port` | Portu | 5900 | 1–65535 |
| `--username` | Sunucu soruyorsa kullanıcı adı (macOS sorar) | yok | |
| `--max-dimension` | Ekran görüntüsünün uzun kenarı, piksel | 1280 | 320–8192 |
| `--idle-timeout` | Son oturumdan sonra bağlantının açık kaldığı süre, saniye | 60 | 0–86400 |
| `--connect-timeout` | Tek bir bağlantı denemesinin süresi, saniye | 10 | 1–120 |
| `--control-idle` | Giriş göndermeyen oturumun denetimi tuttuğu süre, saniye | 30 | 5–3600 |
| `--password-stdin` | Parolayı standart girdiden oku (betikler için) | | |
| `--no-password` | Sunucu parola sormuyor | | |

Değiştirilen profil, çalışan servise bir oturumun bir sonraki bağlanışında ulaşır. `--idle-timeout`, `--control-idle` ve `--max-dimension` o andan itibaren geçerlidir; `--connect-timeout` ve yeni parola bir sonraki bağlanma denemesinde. Yeni bir host, port ya da kullanıcı adı başka bir hedef demektir: o andan sonra bağlanan oturumlar oraya gider, bağlı olanlar yerinde kalır. `set` ile `--no-password` saklanan parolayı unutur.

```bash
claude-kvm-daemon profile add ofis-mac --host 192.168.1.20 --username ben
claude-kvm-daemon profile set ofis-mac --password
claude-kvm-daemon profile set ofis-mac --max-dimension 1600 --control-idle 120
```

### `service`: kurulu servis

```bash
claude-kvm-daemon service install
claude-kvm-daemon service status
claude-kvm-daemon service log [--follow] [--lines <n>] [--clear]
claude-kvm-daemon service print
claude-kvm-daemon service uninstall
```

| Komut | Ne yapar |
|---|---|
| `install` | Programı `~/Library/Application Support/claude-kvm/bin/` altına kopyalar, `~/Library/LaunchAgents/com.claude-kvm.daemon.plist` launchd ajanını yazar ve yükler. Güncellemeden sonra yeniden çalıştırın; servis yeni sürümü böyle alır. |
| `status` | Ajanın kurulu olup olmadığını ve servisin çalıştığını mı yoksa oturum mu beklediğini söyler. |
| `log` | Servis günlüğünün son 50 satırını gösterir: her bağlantı, hata, yeniden deneme ve reddedilen parola, tarih ve saatiyle. `--follow` Ctrl-C'ye kadar eklenenleri göstermeyi sürdürür; `--lines` satır sayısını belirler; `--clear` günlüğü boşaltır, servis çalışırken de. |
| `print` | Ajanın plist'ini `install`'un yazacağı biçimde yazdırır. Hiçbir şeyi değiştirmez. |
| `uninstall` | Servisi durdurur; ajanı, kopyayı ve soketi kaldırır. Profiller, parolalar ve günlük kalır; bir profili ve parolasını `profile remove` ile silin. |

`uninstall`, hangi programdan çalıştırılırsa çalıştırılsın kopyayı kaldırır. Kurulumu yaptığınız programdan çalıştırın: kopyadan çalıştırılırsa ve başka bir kopyanız yoksa elinizde program kalmaz.

Günlükte parola hiç yer almaz. Servis günlüğün büyümesini önler: başlarken ve çalışırken saatte bir, bir megabaytı aşan günlüğü en yeni yarım megabaytına indirir. `service log --clear` günlüğü hemen boşaltır. Her VNC el sıkışmasını görmek için servisi bunun yerine uçbirimde `serve --trace` ile çalıştırın.

### `serve`: uçbirimde servis

```bash
claude-kvm-daemon serve [--log] [--trace] [--socket <yol>] [--idle-exit <saniye>]
```

Aynı servisi Ctrl-C'ye kadar ön planda çalıştırır. Olanı izlemek istediğinizde ya da hiçbir şey kurmak istemediğinizde `service install` yerine bunu kullanın.

| Seçenek | Anlamı |
|---|---|
| `--log` | Servisin yaptıklarını uçbirime yazar: bağlantılar, hatalar, yeniden denemeler. |
| `--trace` | Her VNC el sıkışmasını da yazar. `--log`'u içerir. |
| `--socket` | Başka bir sokette dinler. Oturumlar o zaman `mcp --socket` ile aynı yolla başlatılmalıdır. |
| `--idle-exit` | Oturum ve hedef kalmadan bu kadar saniye geçince çıkar. Verilmezse servis kalır. |

Servis kuruluyken varsayılan soketi launchd tutar ve `serve` onu almayı reddeder; önce servisi kaldırın ya da başka bir `--socket` verin. Tersi de geçerlidir: uçbirimdeki bir `serve` o soketi dinlerken `service install` kurmayı reddeder. Birinin tuttuğu sokette ikinci bir `serve`'i ise hiçbir şey durdurmaz: soketi devralır; bu yüzden tek bir tane çalıştırın.

### `mcp`: oturumun MCP sunucusu

```bash
CLAUDE_KVM_PROFILE=<ad> claude-kvm-daemon mcp [--socket <yol>]
```

Bunu siz çalıştırmazsınız; [Hazırlık](#hazırlık) bölümündeki yapılandırmayla MCP istemciniz çalıştırır. `CLAUDE_KVM_PROFILE` gerekir; verilmezse her araç çağrısı profilin nasıl adlandırılacağını söyler. `--socket`, `serve` başka bir soketle başlatıldıysa servisin soketini adlandırır.

`claude-kvm` npm paketi yalnızca daemon'u bulur ve bu komutu çalıştırır. Sırayla şuralara bakar: `CLAUDE_KVM_DAEMON_PATH`, kurulu servisin çalıştırdığı kopya, `/opt/homebrew/bin`, `PATH`. Mac Apple Silicon değilse, daemon bulunamazsa ya da bulunan daemon 2. sürümden eskiyse bir iletiyle durur. Seçenek aktarmaz: başka bir soketteki servis için daemon'un kendisini `"args": ["mcp", "--socket", "<yol>"]` ile adlandırın.

## Dosyalar

| Yol | İçerik |
|---|---|
| `~/Library/Application Support/claude-kvm/profiles.json` | Profiller, parolasız |
| Oturum anahtar zinciri, servis `claude-kvm` | Profil başına bir parola, profilin adıyla |
| `~/Library/Application Support/claude-kvm/daemon.sock` | Servisin soketi, yalnızca size açık |
| `~/Library/Application Support/claude-kvm/bin/` | Kurulu servisin çalıştırdığı program kopyası |
| `~/Library/LaunchAgents/com.claude-kvm.daemon.plist` | Kurulu servisin ajanı |
| `~/Library/Logs/claude-kvm/daemon.log` | Kurulu servisin günlüğü; `service log` ile okunur |

Parola hiçbir zaman komut satırında, ortam değişkeninde ya da ajana verilmez.

## 2.x'ten geçiş

Sürüm 2, `VNC_HOST`, `VNC_PORT`, `VNC_USERNAME` ve `VNC_PASSWORD` değişkenlerini MCP yapılandırmasından okurdu. Sürüm 3 okumaz: bir profil oluşturun, `CLAUDE_KVM_PROFILE` verin ve o değişkenleri kaldırın. Onları hâlâ taşıyan bir oturuma tam `profile add` komutu söylenir. 2.x hattı [`archive/v2.0.12`](https://github.com/ARAS-Workspace/claude-kvm/tree/archive/v2.0.12) dalında ve npm'de `claude-kvm@2.0.12` olarak durur.

## Lisans

Bu başlatıcı MIT lisanslıdır, bkz. [LICENSE](LICENSE). Daemon'u ayrı bir program olarak çalıştırır ve onun kodunu içermez. Daemon GPL-3.0-or-later ile lisanslıdır; kaynağı [`daemon-tool`](https://github.com/ARAS-Workspace/claude-kvm/tree/daemon-tool) dalındadır.
