import 'package:flutter_test/flutter_test.dart';
import 'package:molia/services/window/tray_tooltip.dart';

void main() {
  test('空闲态只显示品牌名；空曲名不当成曲目', () {
    expect(buildTrayTooltip(brand: 'Molia'), 'Molia');
    expect(buildTrayTooltip(brand: 'Molia', title: '   '), 'Molia');
  });

  test('播放时去掉品牌名，曲名与歌手分行显示', () {
    expect(
      buildTrayTooltip(brand: 'Molia', title: '晴天', artists: '周杰伦'),
      '晴天\n周杰伦',
    );
    expect(buildTrayTooltip(brand: 'Molia', title: '晴天'), '晴天');
  });

  test('超长内容不截断，保留完整曲名与歌手', () {
    expect(
      buildTrayTooltip(
        brand: 'Molia',
        title: '蜘蛛系モノポリー (蜘蛛糸Monopoly)',
        artists: 'sasakure.UK、初音未来 (初音ミク)',
      ),
      '蜘蛛系モノポリー (蜘蛛糸Monopoly)\nsasakure.UK、初音未来 (初音ミク)',
    );
    expect(
      buildTrayTooltip(brand: 'Molia', title: 'A' * 60, artists: 'B' * 60),
      '${'A' * 60}\n${'B' * 60}',
    );
    expect(
      buildTrayTooltip(brand: '一二三四五六七八九十一二三四五六七八九十一二'),
      '一二三四五六七八九十一二三四五六七八九十一二',
    );
  });

  test('元数据换行与连续空白归一', () {
    expect(
      buildTrayTooltip(brand: 'Molia', title: '  A\nB  ', artists: ' C  D '),
      'A B\nC D',
    );
  });
}
