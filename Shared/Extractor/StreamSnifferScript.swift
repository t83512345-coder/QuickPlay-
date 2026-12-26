import Foundation

enum StreamSnifferScript {
    static let handlerName = "quickplay"

    static let source = #"""
    (function() {
      if (window.__quickplaySnifferInstalled) { return; }
      window.__quickplaySnifferInstalled = true;

      function post(payload) {
        try {
          window.webkit.messageHandlers.quickplay.postMessage(payload);
        } catch (e) {}
      }

      function absURL(url) {
        try { return new URL(url, document.baseURI).href; } catch (e) { return String(url || ''); }
      }

      function looksLikeMedia(url) {
        if (!url || typeof url !== 'string') { return false; }
        var u = url.toLowerCase();
        if (u.indexOf('blob:') === 0 || u.indexOf('data:') === 0) { return false; }
        return u.indexOf('.m3u8') !== -1 ||
               u.indexOf('.m3u') !== -1 ||
               u.indexOf('.mp4') !== -1 ||
               u.indexOf('.m4v') !== -1 ||
               u.indexOf('.mov') !== -1 ||
               u.indexOf('mpegurl') !== -1 ||
               u.indexOf('application/vnd.apple.mpegurl') !== -1 ||
               u.indexOf('/hls/') !== -1 ||
               u.indexOf('playlist.m3u8') !== -1;
      }

      function report(url, kind) {
        if (!url) { return; }
        var full = absURL(url);
        if (!full || full.indexOf('blob:') === 0 || full.indexOf('data:') === 0) { return; }
        if (looksLikeMedia(full) || kind === 'video-element' || kind === 'play' || kind === 'src-setter') {
          post({ type: 'stream', url: full, kind: kind || 'network' });
        }
      }

      function scanVideos() {
        var videos = document.querySelectorAll('video');
        for (var i = 0; i < videos.length; i++) {
          var v = videos[i];
          if (v.currentSrc) { report(v.currentSrc, 'video-element'); }
          if (v.src) { report(v.src, 'video-element'); }
          var sources = v.querySelectorAll('source');
          for (var j = 0; j < sources.length; j++) {
            if (sources[j].src) { report(sources[j].src, 'video-element'); }
          }
          if (v.mediaKeys) {
            post({ type: 'drm', reason: 'mediaKeys' });
          }
        }
      }

      try {
        var observer = new MutationObserver(function() { scanVideos(); });
        observer.observe(document.documentElement || document, {
          childList: true,
          subtree: true,
          attributes: true,
          attributeFilter: ['src']
        });
      } catch (e) {}

      if (window.fetch) {
        var origFetch = window.fetch;
        window.fetch = function() {
          try {
            var input = arguments[0];
            var url = (typeof input === 'string') ? input : (input && input.url);
            report(url, 'fetch');
          } catch (e) {}
          return origFetch.apply(this, arguments).then(function(resp) {
            try {
              var ct = resp.headers && resp.headers.get && resp.headers.get('content-type');
              if (ct) {
                var lower = String(ct).toLowerCase();
                if (lower.indexOf('mpegurl') !== -1 || lower.indexOf('mp4') !== -1 || lower.indexOf('video/') === 0) {
                  report(resp.url || '', 'fetch');
                }
              }
            } catch (e) {}
            return resp;
          });
        };
      }

      var origOpen = XMLHttpRequest.prototype.open;
      XMLHttpRequest.prototype.open = function(method, url) {
        try { report(url, 'xhr'); } catch (e) {}
        return origOpen.apply(this, arguments);
      };

      var origPlay = HTMLMediaElement.prototype.play;
      HTMLMediaElement.prototype.play = function() {
        try {
          if (this.currentSrc) { report(this.currentSrc, 'play'); }
          if (this.src) { report(this.src, 'play'); }
        } catch (e) {}
        return origPlay.apply(this, arguments);
      };

      try {
        var desc = Object.getOwnPropertyDescriptor(HTMLMediaElement.prototype, 'src');
        if (desc && desc.set) {
          Object.defineProperty(HTMLMediaElement.prototype, 'src', {
            configurable: true,
            enumerable: desc.enumerable,
            get: desc.get,
            set: function(v) {
              try { report(v, 'src-setter'); } catch (e) {}
              return desc.set.call(this, v);
            }
          });
        }
      } catch (e) {}

      if (navigator.requestMediaKeySystemAccess) {
        var origRMKSA = navigator.requestMediaKeySystemAccess.bind(navigator);
        navigator.requestMediaKeySystemAccess = function(keySystem, configs) {
          try {
            var ks = String(keySystem || '').toLowerCase();
            if (ks.indexOf('fairplay') !== -1 || ks.indexOf('apple.fps') !== -1 ||
                ks.indexOf('widevine') !== -1 || ks.indexOf('playready') !== -1) {
              post({ type: 'drm', reason: keySystem });
            }
          } catch (e) {}
          return origRMKSA(keySystem, configs);
        };
      }

      function snapshot() {
        scanVideos();
        post({
          type: 'context',
          href: location.href,
          referer: document.referrer || location.href,
          origin: location.origin,
          cookie: document.cookie || '',
          userAgent: navigator.userAgent,
          title: document.title || ''
        });
      }

      snapshot();
      document.addEventListener('DOMContentLoaded', snapshot);
      window.addEventListener('load', snapshot);
      setInterval(snapshot, 1000);
    })();
    """#
}
