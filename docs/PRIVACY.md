# Privacy / Конфиденциальность

IPSurf for Mac has no accounts, no analytics, no advertising, no crash reports, no updater of its own and no servers of its
developer in the path of your browsing. The developer receives nothing.

## What is stored, on this Mac only

- **Servers and their keys**: in the login Keychain (not iCloud). Chromium's own storage key is a second Keychain item.
- **Each server's browser**: cookies, site data, caches, tabs, bookmarks, history, permissions, saved passwords and autofill
  entries, in `~/Library/Application Support/IPSurf for Mac/Profiles/<id>`. Time Machine backs these folders up like other
  apps' data; you can exclude them in Time Machine's options.
- **The connection log** and settings (which server is active, the time zone and country of its address). A copy of the log
  you share has every IP address hidden.

Downloads go to your Downloads folder; macOS remembers where a downloaded file came from, as it does for any browser.

## Where traffic goes

Websites, their name lookups and downloads go only to the server you configured: your own, or one whose owner gave you a
key. That server's owner can see which sites you connect to (not the content of HTTPS pages).

When you install a server, the app connects to the address you typed over SSH, uses your password once and adds its own key
for managing that server later. The password is not stored.

## What the app asks on its own

- **The exit check**: when connecting, after network changes and wake, every ten minutes and after failures, three public
  address services (`checkip.amazonaws.com`, `api.ipify.org`, `ipv4.icanhazip.com`) through each connection kind of your
  server. They see the server's address.
- **The time zone**: once per exit address, through your server, a public service (`ipapi.co`, `ipwho.is` or `api.ip.sb`)
  for its time zone and country. Websites then see the server's clock instead of the Mac's; until it is known they see UTC.

## What the browser does not do

Chromium's services that send what you type or visit anywhere are off: search suggestions, Safe Browsing and phishing
protection, translation, AI features, autofill and password-leak uploads, network prediction, metrics, crash reports,
domain reliability, network time, component updates, sign-in and sync. **Without Safe Browsing the browser does not warn
you about known dangerous sites.** Searches from the address bar go to DuckDuckGo through your server; you can choose
another search engine in Settings.

Websites are told «location denied». Camera and microphone are asked per site, and by macOS. Website notifications stay
inside the browser. As in Chrome by default, third-party cookies are allowed; you can block them in Settings → Privacy and
security.

Not routed through your server: macOS's own system services (software updates, certificate and security checks of macOS)
use the Mac's normal network. They are not website traffic.

## Delete everything

Remove a server in **Server → Servers…** (its browser data goes with it; the server itself keeps running — remove it with
`sudo ip-browser-manage uninstall` on the server). Remove the network filter with **IPSurf for Mac → Remove the Network
Filter…**, move the app to the Trash and delete `~/Library/Application Support/IPSurf for Mac`.

---

## По-русски

У IPSurf for Mac нет аккаунтов, аналитики, рекламы, отчётов о сбоях, своего обновления и серверов разработчика на пути
ваших страниц. Разработчик не получает ничего.

**Хранится только на этом Mac:** серверы и ключи — в Связке ключей (не iCloud); у каждого сервера свой браузер (cookie,
данные сайтов, вкладки, закладки, история, разрешения, пароли и автозаполнение) в
`~/Library/Application Support/IPSurf for Mac/Profiles/<id>` — Time Machine копирует эти папки, как данные других программ,
их можно исключить в настройках Time Machine; журнал подключения и настройки. В журнале, которым вы делитесь, все IP-адреса
скрыты.

**Куда идёт трафик:** сайты, поиск их адресов и загрузки — только на настроенный вами сервер. Его владелец видит, к каким
сайтам вы подключаетесь (не содержимое HTTPS). При установке сервера пароль используется один раз и не хранится.

**Что приложение спрашивает само:** при подключении, после смены сети и пробуждения, каждые десять минут и после сбоев —
три службы адреса (`checkip.amazonaws.com`, `api.ipify.org`, `ipv4.icanhazip.com`) через каждый вид подключения; один раз на
адрес выхода — часовой пояс и страну (`ipapi.co`, `ipwho.is` или `api.ip.sb`) через ваш сервер. Пока пояс неизвестен,
сайты видят UTC, но не часы Mac.

**Чего браузер не делает:** службы Chromium, отправляющие набранное или посещённое, выключены: подсказки поиска, Safe
Browsing и защита от фишинга, перевод, функции ИИ, отправка автозаполнения и проверка утёкших паролей, предзагрузка,
метрики, отчёты о сбоях, обновления компонентов, вход и синхронизация. **Без Safe Browsing браузер не предупреждает об
известных опасных сайтах.** Поиск из адресной строки идёт в DuckDuckGo через ваш сервер; другой поисковик выбирается в
настройках. Сайтам отвечают «геопозиция запрещена». Камера и микрофон — по запросу для каждого сайта и от macOS.
Сторонние cookie, как в Chrome, разрешены; их можно запретить в настройках.

Системные службы самой macOS (обновления, проверки безопасности и сертификатов) ходят обычной сетью Mac.

**Удалить всё:** удалить сервер в **Сервер → Серверы…**, убрать сетевой фильтр в меню приложения, переместить программу в
Корзину и удалить `~/Library/Application Support/IPSurf for Mac`.
