enum DownloadStatus { queued, downloading, paused, completed, error }

enum FileType { video, archive, app, audio, image, doc, iso, unknown }

class SegmentInfo {
  final int index;
  final double progress; // 0.0–1.0

  const SegmentInfo({required this.index, required this.progress});

  SegmentInfo copyWith({int? index, double? progress}) =>
      SegmentInfo(index: index ?? this.index, progress: progress ?? this.progress);
}

class DownloadItem {
  final String id;
  final String name;
  final String url;

  /// Where the file is saved, once finished.
  final String path;

  /// The download folder it was added to; the file lands here or in one of its
  /// category subfolders.
  final String folder;

  /// Page the download came from (its `Referer` header), when known.
  final String? referrer;
  final String host;
  final FileType fileType;
  final int totalBytes;
  final int downloadedBytes;
  final int speedBps;
  final int peakBps;
  final DownloadStatus status;
  final int connections;
  final List<SegmentInfo> segments;
  final List<int> speedHistory;
  final DateTime addedAt;
  final DateTime? completedAt;
  final String? checksum;
  final String? checksumAlgo;
  final bool? checksumVerified;

  /// HLS stream download (M3U8 segments made into one file) vs a plain byte-range file.
  final bool isHls;

  /// HLS only: total media segments / segments completed (0 for plain downloads).
  final int segmentTotal;
  final int segmentDone;

  /// Why the download stopped, when its status is [DownloadStatus.error].
  final String? error;

  /// Reconnects after dropped or stalled connections during the latest run.
  final int retryCount;

  /// Runs only during off-peak hours.
  final bool scheduled;

  /// Stopped because its link no longer serves the file; a new link carries
  /// it on from where it stopped.
  final bool linkExpired;

  /// Finished without downloading: a file with its name was already there.
  final bool skipped;

  /// Android: the picked folder the finished file still has to be moved into.
  final String? moveTo;

  /// Downloads are held for the network: the phone is on mobile data and
  /// downloads run only on Wi-Fi.
  final bool networkHeld;

  const DownloadItem({
    required this.id,
    required this.name,
    this.url = '',
    this.path = '',
    this.folder = '',
    this.referrer,
    required this.host,
    required this.fileType,
    required this.totalBytes,
    required this.downloadedBytes,
    required this.speedBps,
    required this.peakBps,
    required this.status,
    required this.connections,
    required this.segments,
    required this.speedHistory,
    required this.addedAt,
    this.completedAt,
    this.checksum,
    this.checksumAlgo,
    this.checksumVerified,
    this.isHls = false,
    this.segmentTotal = 0,
    this.segmentDone = 0,
    this.error,
    this.retryCount = 0,
    this.scheduled = false,
    this.linkExpired = false,
    this.skipped = false,
    this.moveTo,
    this.networkHeld = false,
  });

  double get progress => totalBytes > 0 ? downloadedBytes / totalBytes : 0.0;

  /// Scheduled and waiting for off-peak hours to begin.
  bool get waitingForOffPeak => scheduled && status == DownloadStatus.queued && !networkHeld;

  /// Waiting for Wi-Fi: it would run, but the phone is on mobile data.
  bool get waitingForWifi => networkHeld && status == DownloadStatus.queued;

  /// Every part of the stream is here, and the engine is making the file of them.
  /// Until then a stream's [totalBytes] is an estimate above what has come.
  bool get savingStream =>
      isHls &&
      status == DownloadStatus.downloading &&
      totalBytes > 0 &&
      downloadedBytes >= totalBytes;

  int? get etaSeconds {
    if (speedBps <= 0 || status != DownloadStatus.downloading) return null;
    return ((totalBytes - downloadedBytes) / speedBps).ceil();
  }

  DownloadItem copyWith({
    String? id,
    String? name,
    String? url,
    String? path,
    String? folder,
    String? referrer,
    String? host,
    FileType? fileType,
    int? totalBytes,
    int? downloadedBytes,
    int? speedBps,
    int? peakBps,
    DownloadStatus? status,
    int? connections,
    List<SegmentInfo>? segments,
    List<int>? speedHistory,
    DateTime? addedAt,
    DateTime? completedAt,
    String? checksum,
    String? checksumAlgo,
    bool? checksumVerified,
    bool? isHls,
    int? segmentTotal,
    int? segmentDone,
    String? error,
    int? retryCount,
    bool? scheduled,
    bool? linkExpired,
    bool? skipped,
    bool? networkHeld,
  }) => DownloadItem(
    id: id ?? this.id,
    name: name ?? this.name,
    url: url ?? this.url,
    path: path ?? this.path,
    folder: folder ?? this.folder,
    referrer: referrer ?? this.referrer,
    host: host ?? this.host,
    fileType: fileType ?? this.fileType,
    totalBytes: totalBytes ?? this.totalBytes,
    downloadedBytes: downloadedBytes ?? this.downloadedBytes,
    speedBps: speedBps ?? this.speedBps,
    peakBps: peakBps ?? this.peakBps,
    status: status ?? this.status,
    connections: connections ?? this.connections,
    segments: segments ?? this.segments,
    speedHistory: speedHistory ?? this.speedHistory,
    addedAt: addedAt ?? this.addedAt,
    completedAt: completedAt ?? this.completedAt,
    checksum: checksum ?? this.checksum,
    checksumAlgo: checksumAlgo ?? this.checksumAlgo,
    checksumVerified: checksumVerified ?? this.checksumVerified,
    isHls: isHls ?? this.isHls,
    segmentTotal: segmentTotal ?? this.segmentTotal,
    segmentDone: segmentDone ?? this.segmentDone,
    error: error ?? this.error,
    retryCount: retryCount ?? this.retryCount,
    scheduled: scheduled ?? this.scheduled,
    linkExpired: linkExpired ?? this.linkExpired,
    skipped: skipped ?? this.skipped,
    moveTo: moveTo,
    networkHeld: networkHeld ?? this.networkHeld,
  );
}

class CompletedDownload {
  /// The engine's id; empty for mock data.
  final String id;
  final String url;
  final String name;
  final String path;
  final String host;
  final FileType fileType;
  final int totalBytes;
  final int avgSpeedBps;
  final DateTime completedAt;

  /// The finished file's hash, once worked out, and whether it matched a
  /// digest given when it was added (null when none was).
  final String? checksum;
  final String? checksumAlgo;
  final bool? checksumVerified;

  /// Not downloaded: a file with its name was already there.
  final bool skipped;

  const CompletedDownload({
    this.id = '',
    this.url = '',
    required this.name,
    this.path = '',
    required this.host,
    required this.fileType,
    required this.totalBytes,
    required this.avgSpeedBps,
    required this.completedAt,
    this.checksum,
    this.checksumAlgo,
    this.checksumVerified,
    this.skipped = false,
  });
}
