// The help videos in the guide (#2658). A video appears on a page only when its YouTube id stands here, so nothing
// empty is ever shown. Each language has its own video. With the id goes a still from the video, 1280 x 720 px:
// site/guide/img/video-<name>-<language>.webp. Where each one stands is marked in guide.en.html and guide.ar.html
// as <!-- video:<name> -->; its title is in the two copy files.
export default {
  setup: { en: "", ar: "" },
  family: { en: "", ar: "" },
  problems: { en: "", ar: "" },
  tips: { en: "", ar: "" },
};
