# agy-delegate

[English](README.md) | **Türkçe**

Hacimli kod işlerini resmi [Antigravity CLI](https://antigravity.google) (`agy`) üzerinden Gemini'ye devreden bir [Claude Code](https://code.claude.com/docs) skill'i. Claude kısa bir görev yazar ve sonucu denetler; Gemini kodu inceler, düzenler ve testleri sandbox içinde çalıştırır.

> Yalnızca Windows (PowerShell 5.1). Kişisel bir projedir; Anthropic ve Google ile bağlantısı yoktur.

## Neden
Büyük ve mekanik işler Claude'un kullanım limitini hızla tüketir. Google AI aboneliğin de varsa bu yükü Gemini kotası taşıyabilir. Amaç, Claude'u karar verme ve doğrulama için kullanmak.

## Nasıl çalışır
```
sen → Claude Code → agy-delegate.ps1 → agy (headless) → Gemini
                          │
                          ├─ her çağrıya özel izin dosyası, gizli dosyalar kapalı
                          ├─ shell yalnızca agy'nin terminal sandbox'ında
                          └─ dönen: rapor, diff özeti, gerçekten çalışan komutlar, önce okunacak satırlar
```

| Mod | Ne işe yarar |
|---|---|
| `edit` | `agy/<konu>` branch'inde kod yazar, test eder; `-Fix` ile düzeltme turu yapılır |
| `review` | Çalıştırdığı komutlara dayanan rapor |
| `plan` | İnceler ve plan yazar |
| `discuss` | Web aramalı ikinci görüş, shell yok |
| `image` | Görsel üretir ya da düzenler |

Konuşmalar proje bazında devam eder. Her çağrı, ne kadar Gemini kotası harcadığını gösterir.

## Kurulum
Windows 10/11, Git, Claude Code ve kendi hesabınla giriş yapılmış Antigravity CLI gerekir. Python 3 isteğe bağlıdır (doctor'daki bir sandbox testinde kullanılır).

```powershell
git clone https://github.com/yusaglr/agy-delegate.git
cd agy-delegate
powershell -ExecutionPolicy Bypass -File .\install.ps1
powershell -ExecutionPolicy Bypass -File "$env:USERPROFILE\.claude\skills\agy-delegate\agy-doctor.ps1" -Live
```

Son komut, 5 ucuz Gemini çağrısıyla sandbox'tan çıkmayı dener. Kullandığın agy sürümünde bu test geçmeden hiçbir iş başlamaz. Son doğrulanan sürüm 1.6.5.

Özel notlarını tuttuğun bir klasör varsa `install.ps1 -VaultDir <klasör>` ile korumaya al.

## Kullanım
Claude Code'a normal cümlelerle söyle:

- "`src/` klasörüne type hint eklemeyi Neon'a yaptır, mypy geçsin" (Neon, varsayılan Gemini modelidir)
- "Bu plan için ikinci görüş al"
- "Bu branch'i Gemini'ye incelet"

Ya da wrapper'ı doğrudan çağır:

```powershell
& "$env:USERPROFILE\.claude\skills\agy-delegate\agy-delegate.ps1" -Mode review -WorkDir C:\code\my-repo -Task "Find race conditions in the queue code"
```

`SKILL.md`, kod ve çıktılar İngilizcedir; Claude sana yine kendi dilinde yanıt verir.

## Güvenlik
- Gemini projeye ve shell modlarında kullanıcının araç klasörlerine (Python, uv, npm…) yazabilir. Araç klasörleri her çalışmadan sonra taranır ve değişiklikler bildirilir. `.git` salt okunurdur; ağ, paket kayıtları ve `github.com` indirme sunucularıyla sınırlıdır.
- `.ssh`, `.claude`, `.gemini`, bulut kimlik klasörleri ve not klasörün proje ya da ek klasör olarak verilemez. Korumalı kimlik klasörleri `-IncludeFiles` ve `-Images` için de reddedilir; yalnızca not klasörün ve `~/.claude/skills` içindeki dosyalar açıkça verilebilir.
- Güncelleme izin davranışını değiştirebildiği için bu çağrılarda `agy` otomatik güncellemesi kapalıdır. `agy update` sonrasında doctor'ı yeniden çalıştır.

**Sınırlar**
- Gemini'nin okuduğu proje dosyaları Google'a gider. Paylaşma iznin olmayan kodda kullanma.
- Gizli dosyalar adından tanınır (`.env`, `*.pem`, `*secret*`…). Sıradan bir dosyanın içindeki anahtar yakalanmaz.
- `-Power workflow`, script'ini sandbox **dışında** çalıştırır; izin kuralı `agent(` içeren herhangi bir shell komutunun da sandbox dışına çıkmasına izin verir. Yalnızca güvendiğin repolarda kullan.
- Sandbox `agy`'ye aittir; bu proje onu ayarlar ve sınar, ama garanti edemez.
- `-Mcp` canlı denenmedi.

Ayrıntılar (İngilizce): [security.md](skill/references/security.md) · [options.md](skill/references/options.md)

## Koşullar
Bu araç, değiştirilmemiş `agy`'yi senin hesabınla çağırır. 29 Aralık 2026'da okunduğunda [Antigravity koşulları](https://antigravity.google/terms) ve [SSS](https://antigravity.google/docs/faq) buna izin veriyordu. Değişebilecekleri için kendin de kontrol et. Araç model proxy'si kurmaz, token okumaz, hesap paylaşmaz.

## Dosyalar
| Yol | İçerik |
|---|---|
| `skill/SKILL.md` | Claude'un okuduğu talimatlar |
| `skill/agy-delegate.ps1` | Wrapper |
| `skill/agy-doctor.ps1` | Sağlık ve sızma testleri |
| `skill/agy-clean.ps1`, `skill/agy-watch.ps1` | Eski kayıtları temizleme, canlı log izleme |
| `agents/` | `agy` için yalın ajan tanımları |

## Lisans
[MIT](LICENSE)
