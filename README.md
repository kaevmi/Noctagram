<img src="Telegram/Telegram-iOS/Noctagram.xcassets/Noctagram.appiconset/Noctagram-1024.png" alt="Luna" width="100">

# Noctagram для iOS

Noctagram — неофициальный клиент Telegram для iPhone и iPad. Он сохраняет нативный интерфейс Telegram и добавляет локальные настройки вкладок, папок, профилей и меню чатов.

**[0.1.0 Alpha](docs/releases/v0.1.0-alpha.md)** основана на Telegram 13.5.1 и Swiftgram 13.5.1-374. Первая альфа предназначена для сборки из исходников на Mac с Apple Silicon. Подписанной сборки для iPhone пока нет.

## Сборка для симулятора

Проверенная конфигурация включает Xcode 27.3, симулятор iOS 27.3 и Python 3.13. Выберите Xcode в настройках Command Line Tools. Версии инструментов базового проекта указаны в [versions.json](versions.json). Флаг `--overrideXcodeVersion` позволяет использовать Xcode 27.3 вместо закреплённой версии 27.1.

1. Клонируйте репозиторий командой `git clone --recursive https://github.com/kaevmi/Noctagram.git` и перейдите в каталог `Noctagram`. Если рабочая копия уже есть, перейдите в её корень и выполните `git submodule update --init --recursive`.
2. Получите [собственные параметры Telegram API](https://core.telegram.org/api/obtaining_api_id). Создайте локальную конфигурацию следующими командами.

   ```sh
   mkdir -p build-input
   cp -n build-system/template_minimal_development_configuration.json build-input/noctagram-simulator.local.json
   ```

3. В копии укажите `api_id`, `api_hash`, свой `bundle_id` и `team_id`. Для симулятора без подписания в качестве Team ID можно использовать `0000000000`. Оставьте `sg_config` пустым. Для обновления существующей установки сохраните её Bundle ID и параметры доступа к данным. Не добавляйте локальную конфигурацию, архивы приложения и журналы сборки в Git.
4. Запустите сборку и проверьте архив. Выберите номер сборки выше установленного, если обновляете приложение.

   ```sh
   CONFIG=build-input/noctagram-simulator.local.json
   BUILD_NUMBER=5
   python3 -u build-system/Make/Make.py --overrideXcodeVersion build \
     --configurationPath="$CONFIG" \
     --xcodeManagedCodesigning --disableProvisioningProfiles \
     --buildNumber="$BUILD_NUMBER" --configuration=debug_sim_arm64
   BUNDLE_ID=$(python3 -c 'import json,sys; print(json.load(open(sys.argv[1]))["bundle_id"])' "$CONFIG")
   python3 tools/verify_noctagram.py --build "$BUILD_NUMBER" --bundle "$BUNDLE_ID"
   ```

5. Выберите запущенный симулятор через `xcrun simctl list devices booted` и укажите его UDID в переменной `SIMULATOR_UDID`.

   ```sh
   STAGE=$(mktemp -d)
   unzip -q bazel-bin/Telegram/Swiftgram.ipa -d "$STAGE"
   APP="$STAGE/Payload/Swiftgram.app"
   find "$APP" -type f -exec touch {} +
   xcrun simctl install "${SIMULATOR_UDID:?Set SIMULATOR_UDID}" "$APP"
   xcrun simctl launch "$SIMULATOR_UDID" "$BUNDLE_ID"
   ```

Имя `Swiftgram` сохранилось у внутренней цели Bazel и выходного файла. Обновление времени файлов перед установкой помогает избежать повторного использования старых фреймворков симулятором. После установки временную папку можно удалить.

## Проверки

```sh
python3 -m unittest discover -s build-system/Make/tests
./tools/test_noctagram_settings.sh
```

[Шаблон GitHub Actions](docs/ci/build.yml.example) в этом выпуске отключён. Для включения поместите его в `.github/workflows/build.yml`. Проверка запускается вручную на выделенном macOS ARM64 runner с меткой `xcode-27.3`. Workflow использует пустые тестовые параметры для проверки компиляции без входа в аккаунт. Он не загружает IPA, символы отладки или релизы. Для публичного репозитория используйте изолированный одноразовый runner и проверенную ветку.

## Устройство и ограничения

Для iPhone требуется отдельная сборка `release_arm64` с сертификатом, профилями приложения и расширений, App Groups и соответствующими разрешениями Apple. Симуляторный архив не устанавливается на iPhone. Доступность Passkeys и push-уведомлений зависит от настроек подписанного приложения. Для тестирования входа используйте доступные способы авторизации Telegram.

## Происхождение

Проект основан на [Swiftgram](https://github.com/Swiftgram/Telegram-iOS/tree/13.5.1-374) и [Telegram for iOS](https://github.com/TelegramMessenger/Telegram-iOS). Спасибо их авторам и разработчикам зависимостей. Уведомления об авторстве и лицензии компонентов сохранены в исходниках. При распространении соблюдайте лицензии исходных проектов и зависимостей, публикуйте соответствующие исходники и учитывайте [условия Telegram API](https://core.telegram.org/api/terms) и [рекомендации Telegram](https://core.telegram.org/mtproto/security_guidelines).
