import Foundation

enum StreamSnifferScript {
    static let handlerName = "quickplay"

    static let source = #"""
    (function() {
      if (window.__quickplaySnifferInstalled) { return; }
      window.__quickplaySnifferInstalled = true;

      var inIFrame = false;
      try { inIFrame = window.top !== window.self; } catch (e) { inIFrame = true; }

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

      function classText(node) {
        if (!node) { return ''; }
        try {
          if (typeof node.className === 'string') { return node.className; }
          if (node.className && typeof node.className.baseVal === 'string') { return node.className.baseVal; }
          if (node.getAttribute) { return node.getAttribute('class') || ''; }
        } catch (e) {}
        return '';
      }

      function looksLikeAdToken(text) {
        if (!text) { return false; }
        var value = String(text).toLowerCase();
        return /(^|[^a-z0-9])(ad|ads|advert|advertisement|banner|sidebar|sponsor|sponsored|promo|widget|outstream|vast|vpaid|preroll|pre-roll|taboola|outbrain|doubleclick|popup|popunder)([^a-z0-9]|$)/.test(value);
      }

      function ancestorLooksLikeAd(el) {
        var node = el;
        var depth = 0;
        while (node && depth < 10) {
          var id = '';
          var role = '';
          try { id = node.id || ''; } catch (e) {}
          try { role = (node.getAttribute && (node.getAttribute('data-ad') || node.getAttribute('aria-label') || node.getAttribute('role'))) || ''; } catch (e) {}
          if (looksLikeAdToken(id) || looksLikeAdToken(classText(node)) || looksLikeAdToken(role)) {
            return true;
          }
          node = node.parentElement;
          depth += 1;
        }
        return false;
      }

      function videoMeta(video) {
        var rect = { width: 0, height: 0 };
        try { rect = video.getBoundingClientRect() || rect; } catch (e) {}
        var duration = 0;
        try {
          duration = Number(video.duration);
          if (!isFinite(duration) || duration < 0) { duration = 0; }
        } catch (e) { duration = 0; }
        return {
          width: Number(rect.width) || 0,
          height: Number(rect.height) || 0,
          videoWidth: Number(video.videoWidth) || 0,
          videoHeight: Number(video.videoHeight) || 0,
          duration: duration,
          muted: !!video.muted,
          loop: !!video.loop,
          autoplay: !!video.autoplay,
          controls: !!video.controls,
          adContext: ancestorLooksLikeAd(video),
          inIFrame: inIFrame,
          frameHref: String(location.href || ''),
          frameOrigin: String(location.origin || '')
        };
      }

      function report(url, kind, meta) {
        if (!url) { return; }
        var full = absURL(url);
        if (!full || full.indexOf('blob:') === 0 || full.indexOf('data:') === 0) { return; }
        if (looksLikeMedia(full) || kind === 'video-element' || kind === 'play' || kind === 'src-setter') {
          var payload = {
            type: 'stream',
            url: full,
            kind: kind || 'network',
            inIFrame: inIFrame,
            frameHref: String(location.href || ''),
            frameOrigin: String(location.origin || '')
          };
          if (meta) {
            payload.width = meta.width;
            payload.height = meta.height;
            payload.videoWidth = meta.videoWidth;
            payload.videoHeight = meta.videoHeight;
            payload.duration = meta.duration;
            payload.muted = meta.muted;
            payload.loop = meta.loop;
            payload.autoplay = meta.autoplay;
            payload.controls = meta.controls;
            payload.adContext = meta.adContext;
          }
          post(payload);
        }
      }

      function reportVideo(video, kind) {
        if (!video) { return; }
        var meta = videoMeta(video);
        if (video.currentSrc) { report(video.currentSrc, kind, meta); }
        if (video.src) { report(video.src, kind, meta); }
        var sources = video.querySelectorAll('source');
        for (var j = 0; j < sources.length; j++) {
          if (sources[j].src) { report(sources[j].src, kind, meta); }
        }
        if ((!video.currentSrc && !video.src) || String(video.currentSrc || video.src || '').indexOf('blob:') === 0) {
          post({
            type: 'video-meta',
            width: meta.width,
            height: meta.height,
            videoWidth: meta.videoWidth,
            videoHeight: meta.videoHeight,
            duration: meta.duration,
            muted: meta.muted,
            loop: meta.loop,
            autoplay: meta.autoplay,
            controls: meta.controls,
            adContext: meta.adContext,
            inIFrame: meta.inIFrame,
            frameHref: meta.frameHref,
            frameOrigin: meta.frameOrigin
          });
        }
        if (video.mediaKeys) {
          post({ type: 'drm', reason: 'mediaKeys' });
        }
      }

      function scanVideos() {
        var videos = document.querySelectorAll('video');
        for (var i = 0; i < videos.length; i++) {
          reportVideo(videos[i], 'video-element');
        }
        try {
          var frames = document.querySelectorAll('iframe');
          for (var f = 0; f < frames.length; f++) {
            try {
              var doc = frames[f].contentDocument;
              if (!doc) { continue; }
              var inner = doc.querySelectorAll('video');
              for (var k = 0; k < inner.length; k++) {
                reportVideo(inner[k], 'video-element');
              }
            } catch (e) {}
          }
        } catch (e) {}
      }

      function scanPerformance() {
        try {
          var entries = performance.getEntriesByType('resource') || [];
          for (var i = 0; i < entries.length; i++) {
            if (entries[i] && entries[i].name) {
              report(entries[i].name, 'network');
            }
          }
        } catch (e) {}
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
          if (this && this.tagName && String(this.tagName).toLowerCase() === 'video') {
            reportVideo(this, 'play');
          } else {
            if (this.currentSrc) { report(this.currentSrc, 'play'); }
            if (this.src) { report(this.src, 'play'); }
          }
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
        scanPerformance();
        post({
          type: 'context',
          href: location.href,
          referer: document.referrer || location.href,
          origin: location.origin,
          cookie: document.cookie || '',
          userAgent: navigator.userAgent,
          title: document.title || '',
          inIFrame: inIFrame
        });
      }

      snapshot();
      document.addEventListener('DOMContentLoaded', snapshot);
      window.addEventListener('load', snapshot);
      setInterval(snapshot, 800);
    })();
    """#
}
