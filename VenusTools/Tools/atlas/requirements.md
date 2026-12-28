# 四隅

四隅页首提供收藏、AI 地图助手和账户入口。搜索、天气、足迹、图层和定位入口浮在 Apple 地图上。搜索、规划路线或导航时收起页首。地点和目的地搜索会按地图视野在输入框下方联想地点名和地址，也支持直接输入经纬度。选中候选后在地图上打开地点。用户也可长按地图选点。首次打开时显示上海外滩。 [Apple 地点联想](https://developer.apple.com/documentation/mapkit/mklocalsearchcompleter)

## 地点、路线与足迹

- 收藏地点和 AI 路线可以从「收藏与路线」打开。AI 对话复用现有模型选择和消息组件，将用户意图转换为 2 到 6 个有序站点，支持步行、驾车、骑行和公交。找不到路段时仍可保存已找到的站点和路段。
- AI 地图助手可以使用地图选点和视野中心。点「使用当前位置」后，发送消息时将地图定位附给所选模型。助手可以调用 Apple 地图查询地址和附近地点，搜索结果可以点开地图，也可作为路线站点。
- 可给地点或路线关联已有任务，也可创建带提醒的任务。任务详情可以返回对应地图视图。删除已保存路线后，任务仍可根据保存的坐标打开目的地。旧任务通过可选字段读取，地图关联与任务其他字段一并处理版本和并发编辑。
- 足迹支持手动记录选中地点的到访，以及使用定位记录轨迹。轨迹退到后台时暂停，重新打开后可继续或结束。收藏、路线、到访和轨迹保存在当前设备的应用数据中。

## 候选路线预览

- 点地点卡的「路线」后，顶部显示当前位置、目的地、途经站数和出行方式。可重新选择目的地或重新定位规划。下方方案卡显示预计时间和距离，驾车路线在所有路段都提供红绿灯数量时显示合计。
- 步行、骑行和驾车按服务返回的先后顺序展示至多三条不同路线。多站行程按相同顺位拼接各段，缺少对应顺位时使用该段第一条路线。公交保留原换乘方案。点击方案卡或地图上的备选路线即可切换，「开始导航」沿用所选方案。
- 选中路线使用深色描边和白色方向箭头，备选路线使用浅薄荷色。无分段路况时绿色仅表示选中，驾车卡片标示「未提供分段路况」。有分段路况时绿、黄、红、深红分别表示规划时的畅通、缓行、拥堵和严重拥堵，未覆盖路段为灰色。点定位框图标可重新查看全部方案。 [Apple 备选路线](https://developer.apple.com/documentation/mapkit/mkdirections/request/requestsalternateroutes) [高德路径规划](https://lbs.amap.com/api/webservice/guide/api/newroute)

## 实时导航

- 浏览地图时系统定位点表示当前位置。地点卡显示当前位置时可直接选择目的地。开始导航后，立体车标或方向箭头显示行进位置，路线匹配可信时贴合道路，偏离时显示实测位置。
- 2D 导航以路况颜色标出剩余驾车路线，缺少路况时使用默认引导线。驾车、步行和骑行可通过底部 2D / 3D 按钮切换视角，选择会保存在本机。导航镜头在车标前方留出视野，随速度与路口距离调整比例尺，临近转向时在路线上画出转向箭头。顶部显示距离、转向和紧接的下一步，轻点可查看步骤。底部显示剩余距离、时间和预计到达时间。点「全览」或拖动地图后，可点「回到导航」。更多菜单可切换 3D 行进方向朝上、2D 正北朝上及相机导航。 [高德导航视角](https://lbs.amap.com/api/ios-navi-sdk/guide/custom-ui/showmode-trackmode)
- 转向语音按出行方式和速度安排提前与临近提示，偏航时重新规划。用户发起导航后，定位和语音在锁屏与切换到其他 App 时继续，结束或到达时停止导航定位。足迹仅在前台记录。
- 驾车接近转弯时，四隅根据实际道路和路线几何显示路口放大图，车标按道路定位。安装高德地图的 iPhone 可在导航「更多」中选「用高德地图继续」。单目的地直接发起导航，多站行程把尚未到达的途经点交给高德规划。车道级画面的可用性取决于高德地图支持的设备、版本和路段。 [高德 iOS 导航](https://lbs.amap.com/api/amap-mobile/guide/ios/navi) [高德多途经点](https://lbs.amap.com/api/amap-mobile/guide/ios/route) [高德服务条款](https://cache.amap.com/h5/h5/publish/241/index.html)
- 四隅的 3D 驾车视角默认自动切换昼夜，MapKit 根据底图可用性显示地形和建筑。SceneKit 绘制立体车标，车标靠近屏幕下沿，前方以青绿色引导带标出剩余路线。侧栏在没有分段路况时仅显示全程进度。无实时信号灯数据，不显示灯时倒计时和绿波建议车速。车标、路线起点和镜头随同一个显示刷新时钟移动，按设备能力以每秒 60 帧为目标，停止移动后停止刷新。全览可查看周边实时路况。导航「更多 → 3D 皮肤」可固定日间或夜间，并分别开关沿途天气和节日装饰。
- 车道示意使用随应用提供的 OpenStreetMap 中国区域数据。在设备上按路口位置、来向和实际相连的去向匹配。车道标线明确时，从驾驶员视角按从左到右的顺序绘制箭头，高亮符合本次转向的车道。仅有同向车道数量时绘制分隔线。匹配有歧义时使用路口放大图。可在「设置 → 四隅路线服务」开关示意图并导出原始应用内数据库。 [OpenStreetMap 车道标记](https://wiki.openstreetmap.org/wiki/Key:turn:lanes) [Geofabrik 中国数据](https://download.geofabrik.de/asia/china.html)
- 3D 跟车时，单向道路的车道标线、中心线与路线都能核对的路口，会在转弯前最后一段路面叠加透视车道和转向箭头。覆盖长度取自道路几何，最长约 50 米，车道宽度为示意。车标位置仍来自道路级定位。
- 离线数据库 AtlasLanes.sqlite 基于 © OpenStreetMap 贡献者数据，按 ODbL 1.0 提供。更新时使用 pyosmium，通过 `python scripts/build_atlas_lanes.py china.osm.pbf VenusTools/Tools/atlas/Resources/AtlasLanes.sqlite` 生成，数据快照日期保存在 SQLite 的 metadata 表。 [OpenStreetMap 版权](https://www.openstreetmap.org/copyright) [ODbL 1.0](https://opendatacommons.org/licenses/odbl/1-0/)
- 登录 Venus 自动获取高德 Web 服务 Key，缓存到设备钥匙串。退出登录后可继续使用，在「四隅路线服务」可移除缓存。首次自动配置默认优先高德驾车，尊重已明确选择的偏好。手机直连高德，服务器不转发坐标。「导航中刷新高德路况」默认开启。使用高德驾车路线并匹配定位后，每 60 秒查询从当前位置到下一站以及后续各高德路段的备选方案，每段一次路径规划，必要时另有坐标转换。只将位置、顺序和形状相符的路况应用到原路线。2D、3D、路况条和预计到达时间同步更新，覆盖不完整时灰色表示未知。导航底部显示数据时间和失败状态，120 秒后移除过期颜色。限流或授权失败后退避 5 分钟。前方严重拥堵且同次查询有至少节省 1 分钟和 5% 时间的备选时，提示用户切换，保留剩余途经点。提示最久保留 45 秒，驶离共同路段后失效。 [高德驾车路线和分段路况](https://lbs.amap.com/api/webservice/guide/api/newroute)
- 公交在登录 Venus 自动配置或手动保存个人 Key 后提供步行接驳、线路、站点和换乘引导。走路阶段可用精确定位推进，上下车可手动确认，适合地下定位弱的场景。时间取自规划和行程进度。高德也能为 Apple 路线不可用的驾车、步行、骑行提供备选。 [高德公交规划](https://lbs.amap.com/api/webservice/guide/api/direction/) [高德路线规划](https://lbs.amap.com/api/webservice/guide/api/newroute) [MapKit 公交能力](https://developer.apple.com/documentation/mapkit/mkdirectionstransporttype/transit)
- App 内导航中的相机按钮打开后摄。ARKit 使用 GPS 路线、设备定位和航向，在取景画面叠加前方路线，同时显示小地图和转向提示。相机权限在使用时申请，画面只在设备上预览。定位和跟踪精度决定叠加效果。 [ARKit 方向对齐](https://developer.apple.com/documentation/arkit/arconfiguration/worldalignment-swift.enum/gravityandheading)

导航视角的状态切换沿用 Ferrostar 的设计，屏幕地图使用 MapKit，与 ARKit 相机导航衔接。Ferrostar 和坐标适配中使用的 eviltransform 各自的许可证随应用打包。 [Ferrostar 源码](https://github.com/stadiamaps/ferrostar/tree/83cb03a96ad7239938f1a9fee4075458677d6165/apple) [eviltransform](https://github.com/googollee/eviltransform)

## 3D 驾车皮肤

- 进入 3D 驾车导航后默认跟随沿途天气和当地节日。每 30 秒检查一次当地时间。优先使用 [Open-Meteo 的日出、日落及当地时区](https://open-meteo.com/en/docs)，日出后及日落前各半小时使用暖色。没有日出日落时参考天气服务昼夜标记，再回退到设备当地 06:00 至 18:00 为日间。固定昼夜不改变天气和节日。
- 仅在前台 3D 驾车导航开启天气时查询车辆附近天气，坐标经纬度分别四舍五入到小数点后两位，沿用 Open-Meteo 及 MET Norway。每 10 分钟或距采样位置超过 8 公里尝试刷新，两次请求至少间隔 2 分钟。查询失败时可沿用 20 分钟、16 公里内的结果。关闭天气后停止此项查询，按设备当地时间切换。目的地天气与导航天气独立。
- 晴、云、阴、雨、雷雨、雪和雾分别影响上方天空色调、车身材质、场景照明和引导带配色。雨雪图案静止，雷雨时不闪烁。节日配色仅装饰车辆、面板和仪表，不改变路况颜色。支持元旦、国庆（10 月 1 至 3 日）、圣诞（12 月 24 至 25 日）、农历除夕、春节（正月初一至初七）、元宵、端午和中秋。遇到重叠优先使用农历节日，闰月不重复。以上是装饰日期，并非调休安排。

## 数据来源

- Open-Meteo 默认提供所选地点的天气、四日预报、地面及海平面气压和地形海拔。接口不可用时改用挪威气象研究所提供的天气、四日最高和最低温度、海平面气压和地形海拔。界面标明实际来源、时间基准和可用指标，请求使用所选点的经纬度。Open-Meteo 免费接口用于非商业使用。 [Open-Meteo 预报接口](https://open-meteo.com/en/docs) [挪威气象研究所预报接口](https://docs.api.met.no/doc/locationforecast/HowTO)
- 天气云图通过 NASA GIBS 瓦片叠加在 Apple 地图上。Himawari 与 GOES 覆盖区使用最新可取到的影像，其他地区使用 NOAA-20 日合成图。图层展示实际观测日期或时间。 [NASA GIBS 接口](https://nasa-gibs.github.io/gibs-api-docs/access-basics/) [Himawari 红外产品](https://worldview.earthdata.nasa.gov/?l=Himawari_AHI_Band13_Clean_Infrared)

## AI 联网

四隅地图助手、任务对话、今日总结、录音分析、录音成果生成和智能查找都有默认关闭的联网开关。选择支持原生联网的百炼模型且百炼检索可用时，优先由当前模型检索。其他情况优先使用已配置的 Tavily，其次使用可联网的 GPT。网页检索服务接收本轮搜索文字，当前对话模型根据网页摘要和来源回答。 [百炼联网搜索](https://help.aliyun.com/zh/model-studio/web-search) [Tavily 检索接口](https://docs.tavily.com/documentation/api-reference/endpoint/search) [OpenAI 联网搜索](https://developers.openai.com/api/docs/guides/tools-web-search)

四隅的地点搜索使用 Apple 地图。智能查找的默认模式会查询设备内的任务和录音，开启联网时查网页。

### 城市 3D 与模拟驾驶

- 四隅首页的「3D 模拟」可离线体验城市示例路线。支持暂停、重播、白天、夜景、雨夜和雪夜。路口、灯色、倒计时、摄像头、绿波速度和拥堵数值均为演示数据。
- 驾车跟随视角默认启用「城市 3D 跟车」，可从导航菜单关闭。基于匹配后的定位和导航折线渲染，按位置读取离线 OSM 道路、车道数、建筑轮廓、水面和公园。仅在匹配路口时使用本地车道数据，无法确定的车道及信号不作推测。拖动进入全览，点按打开路线步骤。
- 关闭 3D、定位不可靠、偏航、定位过期或 WebGL 不可用时显示原地图。城市视图使用包内 Three.js 和局部米制坐标，沿用昼夜、天气、节日皮肤，不向网页传递经纬度。
- 导航途中沿用模拟驾驶的跟车机位、街灯、楼群、发光路线与侧边工具。投影气泡显示真实转向点及米数，拥堵提示按最新有效分段路况和当前行程进度计算，分段路况不包含信号灯状态。定位匹配前保留原地图并提示状态。
- 定位与驾车路线匹配后，若正在加载地图包，使用实际路线、车辆位置和导航指令显示「路线 3D · 加载中」。道路底色仅示意路线走向，不附加猜测的车道、路口或建筑。当前区域就绪后在同一画面切换至「城市 3D」，即使车速为零也能更新。相邻区域仍在下载时先显示已就绪的周边数据。高德路况密钥不可用时单独提示实时路况暂停。
- 实车模式的周边数据来自本地分区数据库或内置的 AtlasCity.sqlite，© OpenStreetMap 贡献者，ODbL 1.0。根据地图坐标系转换，定位每移动约一个街区刷新周围约 480 米的要素，按距离最多绘制 1200 项。系统定位与规划路线决定镜头和车标，不识别所在车道或实时环境中的车辆和行人。只渲染有记录的车道分隔和路口转向。道路宽度优先使用 width，缺失时按车道数或道路类型估算。楼高依次采用 height、楼层估算或 6 米示意。窗户为装饰。无数据时回到系统地图。
- 数据库不提交到 Git。使用 Python 和 pyosmium 运行 `python scripts/build_atlas_city.py china.osm.pbf AtlasCity.sqlite`，再运行 `python scripts/pack_atlas_regions.py AtlasCity.sqlite areas`。将各区域数据库、许可说明和最后生成的 areas.json 放到 Venus Remote 的 data/atlas-maps/atlas-cn-20261224/，通过同名 HTTPS 路径只读分发。保留旧客户端的原包和索引。对这个版本目录运行 `python scripts/pack_atlas_nearby.py atlas-cn-20261224 nearby VenusTools/Tools/atlas/Resources/AtlasRegions.json`，先把 nearby 下的小包发布到同一版本目录，再构建包含新索引的 App。请勿覆盖已发布的文件。小包以 0.025 度网格分组，沿用相同的 OSM 数据与许可，已有大包可直接复用。竖屏预览驾车路线时可以手动预下载起点附近的地图。预下载、3D 导航及路线服务设置显示下载进度，设置另显示已接收和总字节量。网络中断时保留部分文件，重试时校验 HTTP Range 后续传。应用在驾车导航匹配位置后按需下载，校验长度和 SHA-256 后离线保存。可在路线服务设置关闭下载或清理已存区域。关闭按需下载且无本地数据、下载失败且无可用数据或区域无覆盖时保留系统地图。更新时使用新版本目录，避免旧索引与新数据混用。若要随包分发，在签名前执行 `python scripts/embed_atlas_city.py unsigned.ipa AtlasCity.sqlite city.ipa`。可使用更小的区域 PBF。原始数据见 [Geofabrik](https://download.geofabrik.de/asia/china.html)，可从四隅路线服务设置导出派生数据库。
