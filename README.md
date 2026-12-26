# WhatsANE host

[English](#english) · [Português](#português) · [Privacy / Privacidade](PRIVACY.md) · [Support / Suporte](SUPPORT.md)

## English

The optional Mac program for the WhatsANE browser extension. It transcribes voice messages on your own computer with Whisper on Core ML, using Apple's Neural Engine when macOS allows it. It opens no network port and does not use the network while transcribing.

**The installer is not available yet.** It will be published under Releases, with its SHA-256.

**Needs:** Apple silicon, macOS 14 or later, Chrome or Edge, and the WhatsANE extension.

### When the installer is published

1. Download the `.pkg` from this repository's Releases, and nowhere else.
2. Run `shasum -a 256 <file>` in Terminal and compare the result with the published value.
3. Open it. macOS will block it, because it is not signed with an Apple certificate. If you decide to trust it, go to System Settings → Privacy & Security → **Open Anyway**.

The SHA-256 shows that the file is the one published here. It does not prove who published it. You can read the code and build it yourself instead.

### Build it

You need Xcode (Swift 5.10 or later). The model download is about 650 MB.

```bash
swift test --package-path native-host
swift build -c release --package-path native-host
native-host/.build/release/whatsane-host prepare --model openai_whisper-large-v3-v20240930_turbo_632MB
scripts/build-host-pkg.sh --extension-id <id shown at chrome://extensions>
```

The last command checks every model file against `native-host/installer/model.sha256` and writes the installer to `dist/`.

### How it works

```mermaid
sequenceDiagram
  participant E as Extension
  participant H as whatsane-host
  E->>H: hello, begin
  loop 30 s chunks
    E->>H: 16-bit PCM audio
  end
  E->>H: end
  H-->>E: progress
  H-->>E: text and language
```

Chrome starts the program and passes the extension's id; ids that were not registered at installation are refused. This does not protect against another program already running as your macOS user.

## Português

O programa opcional para Mac da extensão WhatsANE. Ele transcreve áudios no seu próprio computador com o Whisper em Core ML, usando o Neural Engine da Apple quando o macOS permite. Não abre portas de rede e não usa a rede para transcrever.

**O instalador ainda não está disponível.** Ele será publicado em Releases, com o SHA-256.

**Requisitos:** Apple Silicon, macOS 14 ou mais recente, Chrome ou Edge, e a extensão WhatsANE.

### Quando o instalador for publicado

1. Baixe o `.pkg` só na página Releases deste repositório.
2. Execute `shasum -a 256 <arquivo>` no Terminal e compare o resultado com o valor publicado.
3. Abra o arquivo. O macOS vai bloqueá-lo, porque ele não é assinado com um certificado da Apple. Se decidir confiar nele, vá em Ajustes do Sistema → Privacidade e Segurança → **Abrir Mesmo Assim**.

O SHA-256 mostra que o arquivo é o mesmo publicado aqui. Ele não prova quem o publicou. Se preferir, leia o código e compile você mesmo, com os comandos em [Build it](#build-it).

---

The source is published so that it can be inspected and built. No open-source licence has been chosen, so all rights are reserved. Third-party components keep their own [licences](native-host/installer/licenses/).

WhatsANE is independent. It is not affiliated with, or endorsed by, WhatsApp, Meta, Google or Apple.
