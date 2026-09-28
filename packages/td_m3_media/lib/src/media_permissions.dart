/// MediaPermissions(M3 §4):相册授权能力查询,数据全部来自 PhotoSourceAdapter。
library;

import 'models.dart';
import 'photo_source.dart';

class MediaPermissions {
  final PhotoSourceAdapter adapter;

  const MediaPermissions(this.adapter);

  /// {scope(全部/部分/none), canReadLocation, canReselect}。
  /// 部分授权(selected)是合法且必须如实上报的状态,不是错误。
  MediaCapabilities getCapabilities() => adapter.getCapabilities();
}
