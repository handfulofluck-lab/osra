### Added — production can ask Google and Apple about a purchase through the closed exit (#637, #815)
- The API names a store and a purchase, and nothing else. The exit asks fixed addresses and returns only the fields the
  API needs.
- The Google sign-in and the App Store key live in the exit's task only. The production check refuses both on the API.
- Google's public signing keys come the same way. Without them production would refuse every Google notice.
- Failed, refused and unusually many questions ring. No purchase is logged. Without an answer a plan stays as it is.
