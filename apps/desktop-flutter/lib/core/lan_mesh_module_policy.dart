import 'lan_mesh.dart';

enum MeshModuleSupport { mapped, pending, optIn, unsupported }

final class MeshModuleDescriptor {
  const MeshModuleDescriptor({
    required this.module,
    required this.support,
    required this.label,
    required this.desktopProjection,
    this.sensitive = false,
  });
  final MeshModule module;
  final MeshModuleSupport support;
  final String label, desktopProjection;
  final bool sensitive;
}

const meshModuleDescriptors = <MeshModule, MeshModuleDescriptor>{
  MeshModule.config: MeshModuleDescriptor(
    module: MeshModule.config,
    support: MeshModuleSupport.optIn,
    label: '订阅配置',
    desktopProjection: '仅公开 HTTP(S) 订阅地址候选；移除配置正文、解析器与执行入口，不下载、不启用。',
  ),
  MeshModule.history: MeshModuleDescriptor(
    module: MeshModule.history,
    support: MeshModuleSupport.mapped,
    label: '播放历史',
    desktopProjection: '仅同步已核验来源与站点的播放记录，保留来源边界。',
  ),
  MeshModule.keep: MeshModuleDescriptor(
    module: MeshModule.keep,
    support: MeshModuleSupport.mapped,
    label: '收藏',
    desktopProjection: '仅同步已核验来源与站点的点播收藏；不含直播、站点或分组。',
  ),
  MeshModule.tracks: MeshModuleDescriptor(
    module: MeshModule.tracks,
    support: MeshModuleSupport.optIn,
    label: '轨道偏好',
    desktopProjection: '核验安卓 Track 身份与类型后隔离暂存；未证明桌面剧集绑定的轨道不应用。',
  ),
  MeshModule.devices: MeshModuleDescriptor(
    module: MeshModule.devices,
    support: MeshModuleSupport.optIn,
    label: '设备候选',
    desktopProjection: '仅暂存身份与类型有效的私网设备候选；不连接、不配对、不自动信任。',
  ),
  MeshModule.search: MeshModuleDescriptor(
    module: MeshModule.search,
    support: MeshModuleSupport.optIn,
    label: '搜索历史',
    desktopProjection: '仅映射 keyword 中最多 10 个搜索词；不搜索、不同步搜索结果缓存。',
  ),
  MeshModule.webHome: MeshModuleDescriptor(
    module: MeshModule.webHome,
    support: MeshModuleSupport.optIn,
    label: '网页首页',
    desktopProjection: '仅隔离暂存 web_home_extension 布尔偏好；不导入 HTML、脚本或执行入口。',
  ),
  MeshModule.settings: MeshModuleDescriptor(
    module: MeshModule.settings,
    support: MeshModuleSupport.optIn,
    label: '安全设置',
    desktopProjection: '仅映射主题、历史范围与聚合偏好白名单；不含账号、令牌、代理或任意播放器参数。',
  ),
  MeshModule.spider: MeshModuleDescriptor(
    module: MeshModule.spider,
    support: MeshModuleSupport.optIn,
    label: '爬虫元数据',
    desktopProjection: '仅同步搜索相似度和并发数；不导入清单或可执行文件。',
  ),
  MeshModule.loginState: MeshModuleDescriptor(
    module: MeshModule.loginState,
    support: MeshModuleSupport.optIn,
    label: '登录态元数据',
    desktopProjection: '仅在设备上明确选中后，按共享组与配置档将文件元数据隔离存入系统安全存储；不启用登录、不导入文件或令牌。',
    sensitive: true,
  ),
  MeshModule.remoteRelay: MeshModuleDescriptor(
    module: MeshModule.remoteRelay,
    support: MeshModuleSupport.unsupported,
    label: '远程中继',
    desktopProjection: '桌面端不支持；不导入、不开放控制能力。',
  ),
  MeshModule.mpvConfig: MeshModuleDescriptor(
    module: MeshModule.mpvConfig,
    support: MeshModuleSupport.unsupported,
    label: 'MPV 配置',
    desktopProjection: '桌面端不支持；拒绝任意 MPV 参数和本地路径。',
  ),
  MeshModule.wallpaper: MeshModuleDescriptor(
    module: MeshModule.wallpaper,
    support: MeshModuleSupport.optIn,
    label: '壁纸候选',
    desktopProjection: '仅隔离暂存有大小与像素限制的 PNG；不接受 SVG、脚本或任意路径，不自动设为壁纸。',
  ),
};

const meshDefaultModules = <MeshModule>{MeshModule.history, MeshModule.keep};

/// Proven Android preference names, never desktop-only invented wire keys.
const meshSettingsAllowlist = <String>{
  'theme_mode',
  'global_history_mode',
  'history_aggregation_by_tmdb',
};
MeshModuleDescriptor meshModuleDescriptor(MeshModule module) =>
    meshModuleDescriptors[module]!;
Set<MeshModule> validateMeshModuleSelection(
  Iterable<MeshModule> requested, {
  bool allowUnsupported = false,
}) {
  final selected = <MeshModule>{};
  var unsupported = false;
  for (final module in requested) {
    final support = meshModuleDescriptor(module).support;
    if (support == MeshModuleSupport.pending ||
        support == MeshModuleSupport.unsupported) {
      unsupported = true;
    } else {
      selected.add(module);
    }
  }
  if (unsupported && selected.isEmpty && !allowUnsupported) {
    throw ArgumentError('桌面端暂不支持所选同步模块');
  }
  return Set.unmodifiable(selected);
}

bool isMeshSettingsKeyAllowed(String key) =>
    meshSettingsAllowlist.contains(key);
