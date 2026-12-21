# Dependencies instantiated by factory name, invisible to ELF linkage.
{ plugins, libnice }:
{
  adaptivedemux2 = [
    plugins.playback
    plugins.mpegtsdemux
  ];
  audiolatency = [ plugins.audiotestsrc ];
  camerabin = [
    plugins.encoding
    plugins.multifile
    plugins.videoconvertscale
    plugins.videocrop
    plugins.volume
  ];
  dash = [
    plugins.gio
    plugins.multifile
  ];
  dtls = [ plugins.srtp ];
  dvb = [ plugins.mpegtsdemux ];
  encoding = [
    plugins.playback
    plugins.audioconvert
    plugins.audioresample
    plugins.videoconvertscale
    plugins.videorate
  ];
  faceoverlay = [
    plugins.opencv
    plugins.rsvg
    plugins.videoconvertscale
  ];
  hls = [
    plugins.gio
    plugins.mpegtsmux
    plugins.multifile
  ];
  legacyrawparse = [ plugins.rawparse ];
  playback = [ plugins.typefindfunctions ];
  qroverlay = [ plugins.overlaycomposition ];
  replaygain = [ plugins.volume ];
  resindvd = [ plugins.autoconvert ];
  rist = [
    plugins.rtpmanager
    plugins.udp
  ];
  rtpmanagerbad = [
    plugins.rtpmanager
    plugins.udp
  ];
  rtsp = [
    plugins.rtpmanager
    plugins.udp
  ];
  sdpelem = [
    plugins.app
    plugins.rtpmanager
    plugins.rtsp
  ];
  transcode = [
    plugins.encoding
    plugins.playback
    plugins.audioconvert
    plugins.videoconvertscale
  ];
  uvcgadget = [ plugins.video4linux2 ];
  uvch264 = [ plugins.video4linux2 ];
  v4l2codecs = [ plugins.codecalpha ];
  va = [ plugins.codecalpha ];
  webrtc = [
    plugins.app
    plugins.dtls
    plugins.srtp
    plugins.sctp
    plugins.rtp
    plugins.rtpmanager
    libnice.out
  ];
}
