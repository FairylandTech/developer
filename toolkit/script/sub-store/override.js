// 厂商编码映射表
const vendorCodes = new Map([
  ['ppflight', 'S00'],
  ['zorocloud', 'S01'],
  ['bwh', 'S02'],
  ['aliyun', 'S31'],
  ['aws', 'S41'],
  ['lcayun', 'S91'],
  ['fuidc', 'S92'],
  ['raksmart', 'S93'],
]);

// 协议编码映射表
const protocolCodes = new Map([
  ['vless', 'P01'],
  ['anytls', 'P02'],
]);

// 国家旗帜映射表
const countryFlags = new Map([
  ['TW', '🇨🇳'],
  ['JP', '🇯🇵'],
  ['US', '🇺🇸'],
  ['USA', '🇺🇸'],
  ['SG', '🇸🇬'],
]);

// ISP 编码映射表
const ispCodes = new Map([
  ['AaITR', 'Node01'],
  ['NodeMach', 'Node02'],
  ['USVPS24', 'Node03'],
].map(([name, code]) => [name.toLowerCase(), code]));

// 获取 ISP 编码，忽略大小写，未配置则保留原名
function getIspCode(name) {
  const label = name.trim();
  return ispCodes.get(label.toLowerCase()) || label;
}

function parseTitle(title) {
  // 面板 服务提供商 国家 地区 [服务器编号] [NAT] 线路描述
  const header = /^\S+ (\S+) (\S+) (\S+)(?: (\d+))? (?:NAT )?(.+)$/i;
  const match = title.trim().replace(/\s+/g, ' ').match(header);
  if (!match) return null;

  const [, vendor, country, region, number = '01', route] = match;
  let exitCountry = country;
  let suffix = '';

  if (!/^Native$/i.test(route)) {
    // 兼容 ISP(名称) 以及全角括号
    const isp = /^ISP(?: ?[(（]([^()（）]+)[)）]| ([^()（）]+))$/i.exec(route);
    const transfer = /^Transfer ([^ ()（）]+) ([^()（）]+?)(?: ?\*?[(（]([^()（）]+)[)）])?$/i.exec(route);

    if (isp) {
      const label = getIspCode(isp[1] || isp[2]);
      if (!label) return null;

      suffix = ' ISP ' + label;

    } else if (transfer) {
      const [, destinationCountry, destinationRegion, provider] = transfer;

      if (provider && !provider.trim()) return null;

      exitCountry = destinationCountry;

      suffix = ' -> ' + destinationCountry + ' ' + destinationRegion.trim();

      if (provider) {
        suffix += ' (' + getIspCode(provider) + ')';
      }

    } else {
      return null;
    }
  }

  return {
    vendor,
    country: country.toUpperCase(),
    region,
    number: number.padStart(2, '0'),
    suffix,
    exitCountry
  };
}

function operator(proxies) {
  const offlineTitle = 'AAA·搬砖专线直达洛杉矶·';

  const offlineNode = {
    name: '✈️ ' + offlineTitle + '@ByHean',
    type: 'ss',
    server: 'offline.invalid',
    port: 443,
    cipher: 'aes-128-gcm',
    password: 'offline-placeholder',
    udp: true,
  };

  const seen = new Map();

  const renamed = proxies
    .filter(proxy =>
      proxy.name !== offlineTitle &&
      proxy.name !== offlineNode.name
    )
    .map(proxy => {
      const titles = [
        proxy._subDisplayName,
        proxy._subName
      ].filter(Boolean);

      let route;
      let source;

      for (const title of titles) {
        route = parseTitle(title);

        if (route) {
          source = title;
          break;
        }
      }

      if (!route) {
        throw new Error(
          '订阅标题格式不匹配：' +
          (titles.join(' / ') || '缺少来源名称')
        );
      }

      const vendorCode = vendorCodes.get(
        route.vendor.toLowerCase()
      );

      const protocolCode = protocolCodes.get(
        String(proxy.type).toLowerCase()
      );

      if (!vendorCode) {
        throw new Error('请补充厂商编码：' + route.vendor);
      }

      if (!protocolCode) {
        throw new Error('请补充协议编码：' + proxy.type);
      }

      const prefix = [
        vendorCode + protocolCode,
        route.country,
        route.region,
        route.number
      ].join(' ');

      const sortName = prefix + route.suffix;

      const flag = countryFlags.get(
        route.exitCountry.toUpperCase()
      );

      const name = flag ? flag + ' ' + sortName : sortName;

      const origin = source + ' [' + proxy.type + ']';

      if (seen.has(name)) {
        throw new Error(
          '节点重名 ' + name + '：' +
          seen.get(name) + ' 和 ' + origin
        );
      }

      seen.set(name, origin);

      return {
        sortName,
        node: { ...proxy, name }
      };
    });

  renamed.sort((a, b) =>
    a.sortName.localeCompare(b.sortName, 'en', {
      numeric: true
    })
  );

  return [
    offlineNode,
    ...renamed.map(entry => entry.node)
  ];
}