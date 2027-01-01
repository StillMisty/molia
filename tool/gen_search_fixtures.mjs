// 抓取各平台真实搜索结果，作为 test/fixtures/*.json 快照（用于内置搜索解析测试）。
// 用法：node tool/gen_search_fixtures.mjs
import crypto from 'node:crypto';
import fs from 'node:fs';

const outDir = new URL('../test/fixtures/', import.meta.url);
const write = (name, text) => fs.writeFileSync(new URL(name, outDir), text);

function zzcSign(text) {
  const P1 = [23, 14, 6, 36, 16, 40, 7, 19];
  const P2 = [16, 1, 32, 12, 19, 27, 8, 5];
  const SC = [89, 39, 179, 150, 218, 82, 58, 252, 177, 52, 186, 123, 120, 64, 242, 133, 143, 161, 121, 179];
  const hash = crypto.createHash('sha1').update(text).digest('hex');
  const p1 = P1.map((i) => hash[i] ?? '').join('');
  const p2 = P2.map((i) => hash[i] ?? '').join('');
  const p3 = Buffer.from(SC.map((v, i) => v ^ parseInt(hash.slice(i * 2, i * 2 + 2), 16)));
  const b64 = p3.toString('base64').replace(/[\\/+=]/g, '');
  return `zzc${p1}${b64}${p2}`.toLowerCase();
}

const kwUrl =
  'http://search.kuwo.cn/r.s?client=kt&all=' + encodeURIComponent('周杰伦') +
  '&pn=0&rn=2&uid=794762570&ver=kwplayer_ar_9.2.2.1&vipver=1&show_copyright_off=1&newver=1' +
  '&ft=music&cluster=0&strategy=2012&encoding=utf8&rformat=json&vermerge=1&mobi=1&issubtitle=1';
write('kw.json', await (await fetch(kwUrl)).text());

const kgUrl =
  'https://songsearch.kugou.com/song_search_v2?keyword=' + encodeURIComponent('周杰伦') +
  '&page=1&pagesize=2&userid=0&clientver=&platform=WebFilter&filter=2&iscorrection=1&privilege_filter=0&area_code=1';
write('kg.json', await (await fetch(kgUrl)).text());

const txBody = {
  comm: {
    _channelid: '0', _os_version: '6.2.9200-2', ct: '19', cv: '2151',
    guid: '1F70E520B2EAA7D25E11760783C53CA9', patch: '118',
    psrf_access_token_expiresAt: 0, psrf_qqaccess_token: '', psrf_qqopenid: '',
    psrf_qqunionid: '', tmeAppID: 'qqmusic', tmeLoginType: 0, uin: '0',
    wid: '7223299733393904640',
  },
  'music.search.SearchCgiService': {
    module: 'music.search.SearchCgiService',
    method: 'DoSearchForQQMusicDesktop',
    param: {
      grp: 1, num_per_page: 2, page_num: 1, query: '周杰伦',
      remoteplace: 'txt.newclient.top', search_type: 0,
      searchid: 'AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA12345',
    },
  },
};
const txText = JSON.stringify(txBody);
const txResp = await fetch('https://u.y.qq.com/cgi-bin/musics.fcg?sign=' + zzcSign(txText), {
  method: 'POST',
  headers: { 'User-Agent': 'QQMusic 14090508(android 12)', 'Content-Type': 'application/json' },
  body: txText,
});
write('tx.json', await txResp.text());

// wy：搜索 `api/search/get/web?type=1`（免签名）；ids → weapi 歌曲详情补规范 raw。
const WY_UA =
  'Mozilla/5.0 (Windows NT 10.0; WOW64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/69.0.3497.100 Safari/537.36';
const WY_PUBLIC_KEY = `-----BEGIN PUBLIC KEY-----
MIGfMA0GCSqGSIb3DQEBAQUAA4GNADCBiQKBgQDgtQn2JZ34ZC28NWYpAUd98iZ37BUrX/aKzmFbt7clFSs6sXqHauqKWqdtLkF2KexO40H1YTX8z2lSgBBOAxLsvaklV8k4cBFK9snQXE9/DDaFt6Rr7iVZMldczhC0JNgTz+SHXT6CBHuX3e9SdB1Ua44oncaTWz7OBGLbCiK45wIDAQAB
-----END PUBLIC KEY-----`;
const WY_PRESET_KEY = '0CoJUm6Qyw8W8jud';
const WY_IV = '0102030405060708';
const wyJwk = crypto.createPublicKey(WY_PUBLIC_KEY).export({ format: 'jwk' });
const wyN = BigInt('0x' + Buffer.from(wyJwk.n, 'base64url').toString('hex'));
const wyE = BigInt('0x' + Buffer.from(wyJwk.e, 'base64url').toString('hex'));

function wyRsaNoPaddingHex(message) {
  const m = BigInt('0x' + message.toString('hex'));
  let result = 1n, base = m % wyN, exponent = wyE;
  while (exponent > 0n) {
    if (exponent & 1n) result = (result * base) % wyN;
    base = (base * base) % wyN;
    exponent >>= 1n;
  }
  return result.toString(16).padStart(256, '0');
}

function wyAes(text, key) {
  const cipher = crypto.createCipheriv('aes-128-cbc', Buffer.from(key), Buffer.from(WY_IV));
  return Buffer.concat([cipher.update(Buffer.from(text)), cipher.final()]).toString('base64');
}

function wyWeapiForm(object) {
  const text = JSON.stringify(object);
  const secretKey = Array.from({ length: 16 }, () => Math.floor(Math.random() * 10)).join('');
  const params = wyAes(wyAes(text, WY_PRESET_KEY), secretKey);
  const padded = Buffer.alloc(128);
  Buffer.from(secretKey.split('').reverse().join('')).copy(padded, 128 - 16);
  return { params, encSecKey: wyRsaNoPaddingHex(padded) };
}

async function wyWeapiPost(url, object) {
  const resp = await fetch(url, {
    method: 'POST',
    headers: {
      'User-Agent': WY_UA,
      'Content-Type': 'application/x-www-form-urlencoded',
      origin: 'https://music.163.com',
      Referer: 'https://music.163.com/',
    },
    body: new URLSearchParams(wyWeapiForm(object)).toString(),
  });
  return resp.json();
}

const wySearchUrl =
  'https://music.163.com/api/search/get/web?s=' + encodeURIComponent('周杰伦') +
  '&type=1&offset=0&limit=2';
const wySearch = await (await fetch(wySearchUrl, {
  headers: { 'User-Agent': WY_UA, Referer: 'https://music.163.com/' },
})).json();
if (Array.isArray(wySearch?.result?.songs)) wySearch.result.songs = wySearch.result.songs.slice(0, 2);
write('wy.json', JSON.stringify(wySearch));

const wyIds = (wySearch?.result?.songs ?? []).map((song) => song.id);
const wyDetail = await wyWeapiPost('https://music.163.com/weapi/v3/song/detail', {
  c: `[${wyIds.map((id) => `{"id":${id}}`).join(',')}]`,
  ids: `[${wyIds.join(',')}]`,
});
if (Array.isArray(wyDetail?.songs)) wyDetail.songs = wyDetail.songs.slice(0, 2);
if (Array.isArray(wyDetail?.privileges)) wyDetail.privileges = wyDetail.privileges.slice(0, 2);
write('wy_detail.json', JSON.stringify(wyDetail));

const time = Date.now().toString();
const deviceId = '963B7AA0D21511ED807EE5846EC87D20';
const sign = crypto.createHash('md5')
  .update('周杰伦' + '6cdc72a439cef99a3418d2a78aa28c73' + 'yyapp2d16148780a1dcc7408e06336b98cfd50' + deviceId + time)
  .digest('hex');
const mgSwitch =
  '%7B%22song%22%3A1%2C%22album%22%3A0%2C%22singer%22%3A0%2C%22tagSong%22%3A1%2C%22mvSong%22%3A0%2C%22bestShow%22%3A1%2C%22songlist%22%3A0%2C%22lyricSong%22%3A0%7D';
const mgUrl =
  `https://jadeite.migu.cn/music_search/v3/search/searchAll?isCorrect=0&isCopyright=1&searchSwitch=${mgSwitch}` +
  `&pageSize=2&text=${encodeURIComponent('周杰伦')}&pageNo=1&sort=0&sid=USS`;
const mgResp = await fetch(mgUrl, {
  headers: {
    uiVersion: 'A_music_3.6.1', deviceId, timestamp: time, sign, channel: '0146921',
    'User-Agent':
      'Mozilla/5.0 (Linux; U; Android 11.0.0; zh-cn; MI 11 Build/OPR1.170623.032) AppleWebKit/534.30 (KHTML, like Gecko) Version/4.0 Mobile Safari/534.30',
  },
});
write('mg.json', await mgResp.text());

console.log('fixtures updated:', fs.readdirSync(outDir).join(', '));
