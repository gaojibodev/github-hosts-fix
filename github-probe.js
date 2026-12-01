// HTTPS reachability probe for github.com edge addresses.
// Speaks TLS + HTTP/1.1 with SNI, i.e. exactly what a browser needs, so an
// address that only accepts TCP but never completes TLS is reported as failed.
//
//   node github-probe.js 20.205.243.166 140.82.121.3 ...
//
// stdout, one line per address:
//   <ip> ok <totalMs> <httpStatus> <tlsMs>
//   <ip> fail <reason>
const tls = require('node:tls');

const HOST = 'github.com';
const PORT = 443;
const TIMEOUT = Number(process.env.GITHUB_PROBE_TIMEOUT ?? 6000);
const CONCURRENCY = 6;
const ips = process.argv.slice(2);

function probe(ip) {
  return new Promise((resolve) => {
    const started = Date.now();
    let tlsMs = null;
    let settled = false;
    let socket;
    const finish = (ok, extra) => {
      if (settled) return;
      settled = true;
      clearTimeout(timer);
      try { socket.destroy(); } catch { /* ignore */ }
      resolve(ok ? `${ip} ok ${Date.now() - started} ${extra} ${tlsMs ?? '-'}` : `${ip} fail ${extra}`);
    };
    const timer = setTimeout(() => finish(false, 'timeout'), TIMEOUT);
    socket = tls.connect({
      host: ip,
      port: PORT,
      servername: HOST,
      ALPNProtocols: ['http/1.1'],
      timeout: TIMEOUT,
    }, () => {
      tlsMs = Date.now() - started;
      socket.write(`GET / HTTP/1.1\r\nHost: ${HOST}\r\nUser-Agent: github-hosts-fix/1\r\nAccept: */*\r\nConnection: close\r\n\r\n`);
    });
    socket.on('data', (buf) => {
      const match = buf.toString('utf8').match(/^HTTP\/1\.[01] (\d{3})/);
      finish(true, match ? match[1] : 'garbage');
    });
    socket.on('error', (error) => finish(false, (error.code ?? error.message ?? 'error').toString().slice(0, 40)));
    socket.on('close', () => finish(false, 'closed'));
  });
}

async function main() {
  const results = [];
  for (let index = 0; index < ips.length; index += CONCURRENCY) {
    const batch = ips.slice(index, index + CONCURRENCY);
    results.push(...await Promise.all(batch.map((ip) => probe(ip))));
  }
  for (const line of results) process.stdout.write(`${line}\n`);
}

main().catch((error) => {
  process.stderr.write(`${error.message}\n`);
  process.exit(1);
});
