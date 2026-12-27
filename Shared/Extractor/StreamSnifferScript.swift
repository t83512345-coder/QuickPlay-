import Foundation

enum StreamSnifferScript {
    static let handlerName = "quickplay"

    static func source(interactive: Bool) -> String {
        let flag = interactive ? "true" : "false"
        return "window.__quickplayInteractive = \(flag);\n" + source
    }

    static let source = #"""
    (function() {
      if (window.__quickplaySnifferInstalled) { return; }
      window.__quickplaySnifferInstalled = true;
      var interactiveMode = !!window.__quickplayInteractive;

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

      function unescapeText(text) {
        return String(text || '')
          .replace(/\\u0026/gi, '&')
          .replace(/\\\//g, '/')
          .replace(/\\u002F/gi, '/');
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

      function qualityHint(text) {
        var value = String(text || '').toLowerCase();
        if (value.indexOf('2160') !== -1 || value.indexOf('4k') !== -1) { return 2160; }
        if (value.indexOf('1080') !== -1) { return 1080; }
        if (value.indexOf('720') !== -1) { return 720; }
        if (value.indexOf('480') !== -1) { return 480; }
        if (value.indexOf('360') !== -1) { return 360; }
        return 0;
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

      function report(url, kind, meta, quality) {
        if (!url) { return; }
        var full = absURL(unescapeText(url));
        if (!full || full.indexOf('blob:') === 0 || full.indexOf('data:') === 0) { return; }
        if (looksLikeMedia(full) || kind === 'video-element' || kind === 'play' || kind === 'src-setter') {
          var payload = {
            type: 'stream',
            url: full,
            kind: kind || 'network',
            inIFrame: inIFrame,
            frameHref: String(location.href || ''),
            frameOrigin: String(location.origin || ''),
            quality: quality || qualityHint(full)
          };
          if (meta) {
            payload.width = meta.width;
            payload.height = meta.height;
            payload.videoWidth = meta.videoWidth;
            payload.videoHeight = meta.videoHeight || quality || 0;
            payload.duration = meta.duration;
            payload.muted = meta.muted;
            payload.loop = meta.loop;
            payload.autoplay = meta.autoplay;
            payload.controls = meta.controls;
            payload.adContext = meta.adContext;
          } else if (quality) {
            payload.videoHeight = quality;
          }
          post(payload);
        }
      }

      function scanTextForMedia(text, kind) {
        if (!text) { return; }
        var raw = unescapeText(text);
        var re = /https?:\/\/[^"'\\\s<>]+/g;
        var match;
        while ((match = re.exec(raw)) !== null) {
          var candidate = match[0].replace(/[),.;]+$/, '');
          if (looksLikeMedia(candidate)) {
            report(candidate, kind, null, qualityHint(candidate + ' ' + raw.slice(Math.max(0, match.index - 24), match.index + 24)));
          }
        }
        var rel = /["']([^"']+\.(?:m3u8|mp4|m4v|mov)[^"']*)["']/gi;
        while ((match = rel.exec(raw)) !== null) {
          report(match[1], kind, null, qualityHint(match[1]));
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
            var src = frames[f].src || frames[f].getAttribute('src');
            if (src) {
              post({ type: 'iframe', url: absURL(src), inIFrame: inIFrame });
            }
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

      function scanDocuments() {
        try {
          var scripts = document.querySelectorAll('script');
          for (var i = 0; i < scripts.length; i++) {
            scanTextForMedia(scripts[i].textContent || '', 'script');
          }
        } catch (e) {}
        try {
          var metas = document.querySelectorAll('meta[property="og:video"], meta[property="og:video:url"], meta[property="og:video:secure_url"], meta[name="twitter:player:stream"]');
          for (var m = 0; m < metas.length; m++) {
            report(metas[m].getAttribute('content'), 'meta');
          }
        } catch (e) {}
        try {
          var ld = document.querySelectorAll('script[type="application/ld+json"]');
          for (var n = 0; n < ld.length; n++) {
            scanTextForMedia(ld[n].textContent || '', 'ldjson');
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

      function clickPlayOverlays() {
        var selectors = [
          '.vjs-big-play-button',
          '.play-btn',
          '.play-button',
          '.jw-icon-display',
          '.plyr__control--overlaid',
          'button[aria-label*="Play"]',
          'button[aria-label*="播放"]',
          '[class*="play"]'
        ];
        for (var i = 0; i < selectors.length; i++) {
          try {
            var nodes = document.querySelectorAll(selectors[i]);
            for (var j = 0; j < nodes.length && j < 4; j++) {
              var node = nodes[j];
              if (ancestorLooksLikeAd(node)) { continue; }
              try { node.click(); } catch (e) {}
            }
          } catch (e) {}
        }
        try {
          var videos = document.querySelectorAll('video');
          for (var v = 0; v < videos.length; v++) {
            if (ancestorLooksLikeAd(videos[v])) { continue; }
            try { videos[v].muted = true; videos[v].play(); } catch (e) {}
            try { videos[v].click(); } catch (e) {}
          }
        } catch (e) {}
      }

      try {
        var observer = new MutationObserver(function() { scanVideos(); scanDocuments(); });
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
              var clone = resp.clone();
              clone.text().then(function(text) {
                scanTextForMedia(text, 'fetch');
              }).catch(function() {});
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

      var origSend = XMLHttpRequest.prototype.send;
      XMLHttpRequest.prototype.send = function() {
        try {
          this.addEventListener('load', function() {
            try {
              var ct = '';
              try { ct = String(this.getResponseHeader('content-type') || '').toLowerCase(); } catch (e) {}
              if (this.responseURL) { report(this.responseURL, 'xhr'); }
              if (typeof this.responseText === 'string') {
                scanTextForMedia(this.responseText, 'xhr');
              } else if (ct.indexOf('json') !== -1 || ct.indexOf('mpegurl') !== -1 || ct.indexOf('text') !== -1) {
                scanTextForMedia(String(this.response || ''), 'xhr');
              }
            } catch (e) {}
          });
        } catch (e) {}
        return origSend.apply(this, arguments);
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

      try {
        var origSetAttribute = Element.prototype.setAttribute;
        Element.prototype.setAttribute = function(name, value) {
          try {
            if (String(name).toLowerCase() === 'src') {
              var tag = String(this.tagName || '').toLowerCase();
              if (tag === 'video' || tag === 'source' || tag === 'iframe') {
                report(value, 'src-setter');
              }
            }
          } catch (e) {}
          return origSetAttribute.apply(this, arguments);
        };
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
        scanDocuments();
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
      document.addEventListener('DOMContentLoaded', function() {
        snapshot();
        if (!interactiveMode) {
          setTimeout(clickPlayOverlays, 400);
          setTimeout(clickPlayOverlays, 1600);
        }
      });
      window.addEventListener('load', function() {
        snapshot();
        if (!interactiveMode) {
          setTimeout(clickPlayOverlays, 300);
        }
      });
      setInterval(snapshot, 800);
    })();
    """#
}
