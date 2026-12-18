import { readFileSync } from 'node:fs';
import { runInNewContext } from 'node:vm';
import { test } from 'node:test';
import assert from 'node:assert/strict';

const source = readFileSync(new URL('../Shared/Capture.html', import.meta.url), 'utf8')
    .split('<script>')[1].split('</script>')[0];

function setup() {
    const events = [];
    const permission = Promise.withResolvers();
    const track = { stop() { events.push('stopped'); } };
    const stream = { getTracks: () => [track], getAudioTracks: () => [track] };
    const node = { connect() {}, disconnect() {} };
    const page = {
        window: { addEventListener() {}, webkit: { messageHandlers: {
            voice: { postMessage: message => events.push(message.type) }
        }}},
        document: { addEventListener() {} },
        performance: { now: () => page.time },
        time: 0, btoa,
        setInterval(callback) { page.tick = callback; },
        clearInterval() {},
        navigator: { mediaDevices: { getUserMedia() { events.push('request'); return permission.promise; } } },
        AudioContext: class {
            async resume() {}
            async close() { events.push('closed'); }
            createMediaStreamSource() { return { connect() {} }; }
            createScriptProcessor() { return node; }
        }
    };
    runInNewContext(source, page);
    return { page, node, events, allow: () => permission.resolve(stream) };
}

test('no automatic capture, single open, stop before completion', async () => {
    const { page, events, allow, node } = setup();
    page.navigator.audioSession = { type: 'auto' };
    assert.deepEqual(events, []);
    allow();
    await Promise.all([page.begin(), page.begin()]);
    assert.equal(page.navigator.audioSession.type, 'auto');
    const frame = { inputBuffer: { getChannelData: () => new Float32Array(2048) } };
    node.onaudioprocess(frame);
    page.endCapture();
    node.onaudioprocess(frame);
    assert.deepEqual(events, ['request', 'pcm', 'stopped', 'closed', 'done']);
});

test('permission arriving after cancellation releases track', async () => {
    const { page, events, allow } = setup();
    const pending = page.begin();
    page.endCapture();
    allow();
    await pending;
    assert.deepEqual(events, ['request', 'done', 'stopped']);
});

test('heartbeat expiry stops capture', async () => {
    const { page, events, allow } = setup();
    allow();
    await page.begin();
    page.time = 2500;
    page.beat();
    page.time = 4000;
    page.tick();
    assert.deepEqual(events, ['request']);
    page.time = 5800;
    page.tick();
    assert.deepEqual(events, ['request', 'stopped', 'closed', 'error']);
});

test('distinguishes WebKit permission denial from hardware failure', async () => {
    for (const [name, expected] of [['NotAllowedError', 'denied'], ['NotReadableError', 'unavailable']]) {
        const { page, events } = setup();
        page.navigator.mediaDevices.getUserMedia = async () => { throw {name}; };
        await page.begin();
        assert.deepEqual(events, [expected]);
    }
});
