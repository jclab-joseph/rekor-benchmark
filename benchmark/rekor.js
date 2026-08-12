import http from 'k6/http';
import { check } from 'k6';
import { b64encode } from 'k6/encoding';
import { Counter, Trend } from 'k6/metrics';

const requests = new Counter('rekor_requests');
const successes = new Counter('rekor_successes');
const failures = new Counter('rekor_failures');
const requestDuration = new Trend('rekor_request_duration', true);

const version = __ENV.REKOR_VERSION || 'v1';
const baseURL = __ENV.REKOR_URL || (version === 'v1' ? 'http://localhost:3000' : 'http://localhost:3003');
const warmupDuration = __ENV.WARMUP || '10s';
const testDuration = __ENV.DURATION || '60s';
const vus = Number(__ENV.VUS || 20);
const payloadBytes = Number(__ENV.PAYLOAD_BYTES || 128);
const phase = __ENV.PHASE || 'benchmark';

export const options = {
  vus: phase === 'warmup' ? Math.max(1, Math.min(vus, 5)) : vus,
  duration: phase === 'warmup' ? warmupDuration : testDuration,
  thresholds: {
    rekor_failures: ['count==0'],
  },
  summaryTrendStats: ['avg', 'min', 'med', 'max', 'p(90)', 'p(95)', 'p(99)'],
  noConnectionReuse: false,
  userAgent: 'rekor-v1-v2-benchmark/1.0',
};

const vuKeys = {};

function bytesToHex(buffer) {
  return Array.from(new Uint8Array(buffer), (b) => b.toString(16).padStart(2, '0')).join('');
}

function rawSignatureToDER(rawSignature) {
  const encodeInteger = (integer) => {
    let offset = 0;
    while (offset < integer.length && integer[offset] === 0) offset++;
    if (offset === integer.length) return new Uint8Array([0x02, 0x01, 0x00]);
    const trimmed = integer.slice(offset);
    const needsPadding = trimmed[0] >= 0x80;
    const result = new Uint8Array(2 + trimmed.length + (needsPadding ? 1 : 0));
    result[0] = 0x02;
    result[1] = trimmed.length + (needsPadding ? 1 : 0);
    result.set(trimmed, needsPadding ? 3 : 2);
    return result;
  };

  const r = encodeInteger(rawSignature.slice(0, 32));
  const s = encodeInteger(rawSignature.slice(32, 64));
  const result = new Uint8Array(2 + r.length + s.length);
  result[0] = 0x30;
  result[1] = r.length + s.length;
  result.set(r, 2);
  result.set(s, 2 + r.length);
  return result;
}

function artifactBytes() {
  const seed = `rekor-benchmark-${Date.now()}-${__VU}-${__ITER}-${Math.random()}-`;
  const bytes = new Uint8Array(payloadBytes);
  for (let i = 0; i < bytes.length; i++) bytes[i] = seed.charCodeAt(i % seed.length);
  return bytes;
}

async function getPrivateKey(privateKeyJwk) {
  if (!vuKeys[__VU]) {
    vuKeys[__VU] = await crypto.subtle.importKey(
      'jwk', privateKeyJwk, { name: 'ECDSA', namedCurve: 'P-256' }, false, ['sign'],
    );
  }
  return vuKeys[__VU];
}

async function makeRequest(data) {
  const artifact = artifactBytes();
  const digest = await crypto.subtle.digest('SHA-256', artifact);
  const privateKey = await getPrivateKey(data.privateKeyJwk);
  const rawSignature = await crypto.subtle.sign(
    { name: 'ECDSA', hash: 'SHA-256' }, privateKey, artifact,
  );
  const signature = b64encode(rawSignatureToDER(new Uint8Array(rawSignature)));

  if (version === 'v1') {
    return {
      url: `${baseURL}/api/v1/log/entries`,
      body: {
        apiVersion: '0.0.1',
        kind: 'hashedrekord',
        spec: {
          data: { hash: { algorithm: 'sha256', value: bytesToHex(digest) } },
          signature: {
            content: signature,
            format: 'x509',
            publicKey: { content: data.publicKeyPEMBase64 },
          },
        },
      },
    };
  }

  return {
    url: `${baseURL}/api/v2/log/entries`,
    body: {
      hashedRekordRequestV002: {
        digest: b64encode(digest),
        signature: {
          content: signature,
          verifier: {
            keyDetails: 'PKIX_ECDSA_P256_SHA_256',
            publicKey: { rawBytes: data.publicKeyDERBase64 },
          },
        },
      },
    },
  };
}

async function submit(data, measured) {
  const request = await makeRequest(data);
  const response = http.post(request.url, JSON.stringify(request.body), {
    headers: { 'Content-Type': 'application/json', Accept: 'application/json' },
    timeout: '30s',
  });
  const ok = check(response, { 'entry created (HTTP 201)': (r) => r.status === 201 });

  if (measured) {
    requests.add(1);
    requestDuration.add(response.timings.duration);
    if (ok) successes.add(1);
    else failures.add(1);
  }
  if (!ok) console.error(`${version}: HTTP ${response.status}: ${String(response.body).slice(0, 500)}`);
}

export default async function(data) {
  await submit(data, phase === 'benchmark');
}

export async function setup() {
  const healthPath = version === 'v1' ? '/ping' : '/healthz';
  const response = http.get(`${baseURL}${healthPath}`, { timeout: '10s' });
  if (response.status !== 200) throw new Error(`${version} health check failed: HTTP ${response.status}`);

  const pair = await crypto.subtle.generateKey(
    { name: 'ECDSA', namedCurve: 'P-256' }, true, ['sign', 'verify'],
  );
  const privateKeyJwk = await crypto.subtle.exportKey('jwk', pair.privateKey);
  const publicKeyDER = await crypto.subtle.exportKey('spki', pair.publicKey);
  const publicKeyDERBase64 = b64encode(publicKeyDER);
  const publicKeyPEM = `-----BEGIN PUBLIC KEY-----\n${publicKeyDERBase64}\n-----END PUBLIC KEY-----\n`;
  return {
    privateKeyJwk,
    publicKeyDERBase64,
    publicKeyPEMBase64: b64encode(publicKeyPEM),
  };
}

export function handleSummary(data) {
  if (phase === 'warmup') return { stdout: `${version}: warm-up complete\n` };
  const outputPath = __ENV.RESULT_PATH || `/results/${version}-summary.json`;
  const values = data.metrics.rekor_request_duration?.values || {};
  const count = data.metrics.rekor_requests?.values?.count || 0;
  const failed = data.metrics.rekor_failures?.values?.count || 0;
  const line = `${version}: requests=${count}, failures=${failed}, avg=${(values.avg || 0).toFixed(2)}ms, p95=${(values['p(95)'] || 0).toFixed(2)}ms\n`;
  return { stdout: line, [outputPath]: JSON.stringify(data, null, 2) };
}
