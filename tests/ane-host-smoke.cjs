// End-to-end check of the installed native host over its real stdio protocol.
// Synthetic audio only: pass a 16 kHz mono 16-bit WAV as the first argument.
//   node tests/ane-host-smoke.cjs /path/to/speech.wav [language]
const {spawn} = require('node:child_process');
const fs = require('node:fs');
const os = require('node:os');
const path = require('node:path');

const appDir = path.join(os.homedir(), 'Library/Application Support/WhatsANE');
const binary = process.env.WHATSANE_HOST || path.join(appDir, 'bin/whatsane-host');
const config = JSON.parse(fs.readFileSync(process.env.WHATSANE_CONFIG || path.join(appDir, 'host.json'), 'utf8'));
const origin = process.env.WHATSANE_ORIGIN || config.allowedOrigins?.[0];
const [wavPath, language = 'auto'] = process.argv.slice(2);
if (!wavPath || !origin) { console.error('usage: ane-host-smoke.cjs <16k-mono-s16.wav> [language]'); process.exit(64); }

function pcmFromWav(file) {
  const wav = fs.readFileSync(file);
  if (wav.toString('ascii', 0, 4) !== 'RIFF' || wav.toString('ascii', 8, 12) !== 'WAVE') throw new Error('Not a WAV file');
  let offset = 12, format, data;
  while (offset + 8 <= wav.length) {
    const id = wav.toString('ascii', offset, offset + 4), size = wav.readUInt32LE(offset + 4);
    if (id === 'fmt ') format = {code:wav.readUInt16LE(offset + 8), channels:wav.readUInt16LE(offset + 10), rate:wav.readUInt32LE(offset + 12), bits:wav.readUInt16LE(offset + 22)};
    if (id === 'data') data = wav.subarray(offset + 8, Math.min(offset + 8 + size, wav.length));
    offset += 8 + size + (size % 2);
  }
  if (!format || !data || format.code !== 1 || format.channels !== 1 || format.rate !== 16000 || format.bits !== 16) {
    throw new Error('Expected 16 kHz mono 16-bit PCM WAV');
  }
  return data;
}

const pcm = pcmFromWav(wavPath);
const host = spawn(binary, [origin], {stdio:['pipe', 'pipe', 'inherit']});
const send = message => {
  const body = Buffer.from(JSON.stringify(message));
  const header = Buffer.alloc(4);
  header.writeUInt32LE(body.length);
  host.stdin.write(Buffer.concat([header, body]));
};
const started = Date.now();
const deadline = setTimeout(() => { console.error('Smoke deadline exceeded'); host.kill(); process.exit(1); }, 15 * 60 * 1000);
let buffered = Buffer.alloc(0), progress = 0;

host.stdout.on('data', data => {
  buffered = Buffer.concat([buffered, data]);
  while (buffered.length >= 4 && buffered.length >= 4 + buffered.readUInt32LE(0)) {
    const length = buffered.readUInt32LE(0);
    const message = JSON.parse(buffered.subarray(4, 4 + length).toString('utf8'));
    buffered = buffered.subarray(4 + length);
    if (message.type === 'hello') {
      console.log(JSON.stringify({hello:message}));
      if (message.state !== 'ready') { console.error('Host has no model'); process.exit(1); }
      const chunkBytes = 480000 * 2;
      send({type:'begin', id:'smoke-1', sampleRate:16000, totalSamples:pcm.length / 2, language});
      for (let seq = 0; seq * chunkBytes < pcm.length; seq++) {
        send({type:'chunk', id:'smoke-1', seq, pcm16:pcm.subarray(seq * chunkBytes, (seq + 1) * chunkBytes).toString('base64')});
      }
      send({type:'end', id:'smoke-1'});
    } else if (message.type === 'progress') {
      progress++;
    } else {
      clearTimeout(deadline);
      console.log(JSON.stringify({...message, progress, wallMs:Date.now() - started}));
      host.stdin.end();
      process.exitCode = message.type === 'result' && message.text?.trim() ? 0 : 1;
    }
  }
});
host.on('exit', code => { if (code) process.exitCode = 1; });
send({type:'hello', protocol:1});
