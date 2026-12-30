# Noctagram: сборки и приватные обновления

Состояние для 0.2.1 Alpha: готовый шаблон — [`build.yml.example`](build.yml.example).
Публикация активного `.github/workflows/noctagram-build.yml` была отклонена GitHub: существующий Personal Access Token
не имеет scope `workflow`. Поэтому активный workflow не включён в опубликованный исходный код.
Для включения нужны разрешение на изменение workflows (scope `workflow` для classic PAT или соответствующее Workflows write)
и копирование шаблона в `.github/workflows/noctagram-build.yml` через авторизованный доступ.
Удалённый запуск и доставка через App Store Connect / Ad Hoc **не проверены**.
Локальная release_arm64 сборка №8 подписана прежней development-подписью и установлена поверх build 7;
проверены одинаковые entitlements приложения и шести расширений. Устройство подтвердило build 8.
Пользователь подтвердил работу приложения на iPhone после обновления. Это локальное обновление, не канал автообновления.

## Что подготовлено в шаблоне

После активации шаблона push в `main` или ручной `workflow_dispatch` запускает последовательную проверку simulator/debug и device/release.
Нужен отдельный одноразовый Apple Silicon runner с метками `macOS`, `ARM64`, `xcode-27.3`,
`noctagram-ci-ephemeral`, Xcode 27.3, Python 3 и минимум 30 ГиБ свободного места для чистой сборки.
Bazel и остальные версии определяет исходное дерево. Runner должен быть зарегистрирован в `kaevmi/Noctagram`;
read-only API подтвердил отсутствие зарегистрированных runner в репозитории. На публичном репозитории нельзя подключать персональный Mac
с аккаунтами/сертификатами. После задания runner вместе с рабочим каталогом и кэшами уничтожается.
Workflow не запускает код из pull request, использует checkout по commit SHA и read-only GITHUB_TOKEN.

Конфигурация создаётся заново с фиктивными Telegram API параметрами и отдельным Bundle ID.
Локальные `*.local.json`, keychain, сертификаты и профили не читаются. IPA не загружается ни в artifacts,
ни в Release. Сборочный номер — `8 + github.run_number` (первый — 9); локальная проверка версии — build 8.
Это автоматизация компиляции и тестов, не канал установки. При смене workflow/канала доставки номер нужно
сверить с максимальным уже загруженным в App Store Connect и поднять при необходимости.

## Предпочтительный канал: закрытый TestFlight

Нужны действующая Apple Developer Program той же команды, App Store Connect app record для существующего
Bundle ID, подходящая distribution-подпись и App Store provisioning profiles для приложения и всех расширений,
а также разрешённый API-доступ к загрузке сборок. Роль для загрузки: Account Holder, Admin, App Manager или Developer.
Внутренняя группа доступна пользователям App Store Connect с доступом к приложению (до 100). Для тестеров без
такой роли нужна закрытая внешняя группа и применимая Beta App Review, без публичной ссылки.
TestFlight поддерживает автоматические обновления, которые тестер включает в TestFlight; beta build действует 90 дней.

Проверенный локальный профиль старой подписи — development (`get-task-allow=true`), для одного устройства,
с истечением 2027-01-05. Это не профиль App Store/TestFlight и не доказательство доступа к App Store Connect.
Закрытые ключи не экспортировались. Сертификаты, профили, токены и IPA не выгружались на GitHub или внешний сервер; прежние профили использованы только для локального обновления этого iPhone.
Пользователь подтвердил: есть только прежняя локальная подпись, доступ к платной команде / App Store Connect не предоставлен.

До подключения signed-job нужны:

1. Подтверждение прав на прежнюю команду и соответствующий App Store Connect app record.
2. Distribution-сертификат с доступным CI закрытым ключом, действующие профили всех targets и разрешённые
   capabilities; хранение в защищённом CI environment/secret store, с временным keychain и удалением после job.
3. Минимальный API-доступ App Store Connect для загрузки, выбранная закрытая группа тестеров.
4. Отдельная согласованная конфигурация Telegram API для доставки: текущие личные параметры не публикуются.
5. Проверка подписанного архива и реального обновления **поверх** 0.2.0 build 7 с сохранением данных.

До этих проверок workflow намеренно не содержит загрузчика, секретов подписи и включаемого флагом deploy-job.
Один GitHub Release не позволяет iOS обновить локально подписанную установку.

## Совместимость с установленным приложением

Локальная исходная подпись: Bundle ID `org.forkdev.messenger`, application identifier
`222PZU8H46.org.forkdev.messenger`, App Group `group.org.forkdev.messenger`.
Реальные entitlements сохранённого подписанного 0.2.0 build 7 проверены: team identifier `222PZU8H46`,
keychain group приложения `222PZU8H46.org.forkdev.messenger`, App Group `group.org.forkdev.messenger`.
Шесть расширений имеют App IDs с суффиксами `.Widget`, `.BroadcastUpload`, `.SiriIntents`,
`.NotificationContent`, `.NotificationService`, `.Share`; их keychain groups совпадают с их App IDs,
а App Group общий с приложением. У всех development `get-task-allow=true`.
Перед доставкой необходимо сверить эти значения с **новым подписанным архивом** и разрешениями его профилей,
а также push environment и другие capabilities. Локальное development-обновление с совпадающими entitlements проверено на этапе установки; оно не подтверждает совместимость будущей distribution-подписи или TestFlight.
Смена команды или Bundle ID не является безопасным обновлением существующей установки и не решает перенос данных.
Совпадение строки Bundle ID само по себе недостаточно. Переход development → TestFlight с сохранением данных
здесь ещё не проверен; нельзя обещать сохранение авторизации до испытания подписанного обновления.
Не удалять установленное приложение, не очищать контейнеры, не менять идентичность ради обхода подписи.

## Если TestFlight недоступен

Санкционированная альтернатива для небольшой группы — Ad Hoc distribution той же платной команды:
зарегистрированные UDID, distribution-сертификат, Ad Hoc profiles всех targets и приватная HTTPS/MDM-доставка.
Ad Hoc не требует Xcode на каждом телефоне, но регистрацию устройств и срок профилей всё равно нужно обслуживать.
Это не универсальное автоматическое обновление: обычная web-доставка требует действия пользователя;
управляемая установка возможна только при соответствующем реальном MDM-enrollment.
В данной сессии подходящие Ad Hoc profiles, hosting/MDM и полномочия не подтверждены.
Personal Team/development-профиль не превращается в TestFlight или Ad Hoc благодаря GitHub Actions.
Enterprise distribution подходит только организации с соответствующими полномочиями и допустимой аудиторией,
а региональные альтернативные способы Apple требуют отдельных условий; они не являются доступной заменой по умолчанию.

## Источники Apple

- [TestFlight](https://developer.apple.com/testflight/)
- [Внутренние тестеры и автоматическая раздача](https://developer.apple.com/help/app-store-connect/test-a-beta-version/add-internal-testers)
- [Загрузка сборок и необходимые роли](https://developer.apple.com/help/app-store-connect/manage-builds/upload-builds)
- [Автоматические обновления TestFlight и срок beta](https://testflight.apple.com/)
- [App Groups](https://developer.apple.com/documentation/BundleResources/Entitlements/com.apple.security.application-groups)
- [Доступ к keychain по группам](https://developer.apple.com/documentation/xcode/configuring-keychain-sharing)
- [Ad Hoc provisioning](https://developer.apple.com/help/account/provisioning-profiles/create-an-ad-hoc-provisioning-profile)
- [Доставка зарегистрированным устройствам](https://help.apple.com/xcode/mac/current/en.lproj/dev7ccaf4d3c.html)
