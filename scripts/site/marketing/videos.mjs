// The help videos on OSRA's YouTube channel: one set for a child's Android phone, one for a child's iPhone, English on the
// English pages and Arabic on the Arabic ones. An empty id shows nothing. The ids are filled in only when the videos may go
// online (after the privacy policy that describes them): the films are unlisted, so an id in this public file opens them.
const none = () => ({ en: "", ar: "" });
const set = () => ({ setup: none(), family: none(), problems: none(), tips: none() });
export default { android: set(), iphone: set() };
