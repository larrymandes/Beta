import Foundation

// Only public post paths leave the page. Do not copy request headers, cookies,
// signed media URLs or account data into the native feed.
enum BetaClipsDiscovery {
    static let observe = #"""
    (() => {
      if (location.protocol !== 'https:' ||
          !['www.tiktok.com','m.tiktok.com','tiktok.com'].includes(location.hostname) ||
          !/^\/(?:foryou|for-you)?\/?$/.test(location.pathname)) return;
      const paths = new Set();
      const accept = body => {
        for (const item of (body?.itemList || body?.item_list || []).slice(0,40)) {
          const post = item?.itemStruct || item;
          if (!post?.video || post.isAd || post.imagePost || post.privateItem ||
              post.isProhibited || post.author?.isEmbedBanned) continue;
          const name = post.author?.uniqueId || post.author?.unique_id;
          const id = post.id || post.aweme_id;
          if (typeof name === 'string' && typeof id === 'string' &&
              /^[a-zA-Z0-9_.]{1,64}$/.test(name) && /^\d{12,24}$/.test(id)) {
            paths.add('/@' + name + '/video/' + id);
          }
          if (paths.size >= 40) break;
        }
      };
      const feed = value => {
        try {
          const u = new URL(value);
          return u.protocol === 'https:' && ['www.tiktok.com','m.tiktok.com','tiktok.com'].includes(u.hostname)
            && /^\/api\/(?:recommend|foryou)\/item_list\/?$/.test(u.pathname);
        } catch { return false; }
      };
      Object.defineProperty(window,'__doggygramPostPaths',{value:()=>Array.from(paths)});
      const originalFetch = window.fetch;
      window.fetch = function(...args) {
        const promise = originalFetch.apply(this,args);
        promise.then(response => {
          if (response.ok && feed(response.url)) return response.clone().json().then(accept);
        }).catch(()=>{});
        return promise;
      };
      const send = XMLHttpRequest.prototype.send;
      XMLHttpRequest.prototype.send = function(...args) {
        this.addEventListener('load',function() {
          if (this.status !== 200 || !feed(this.responseURL)) return;
          try { accept(this.responseType === 'json' ? this.response : JSON.parse(this.responseText)); } catch {}
        },{once:true});
        return send.apply(this,args);
      };
    })()
    """#

    static let snapshot = #"""
    (() => {
      const paths = new Set();
      const add = value => {
        if (typeof value !== 'string') return;
        try {
          const u = new URL(value,location.href);
          if (u.protocol !== 'https:' || !['www.tiktok.com','m.tiktok.com','tiktok.com'].includes(u.hostname)) return;
          const path = u.pathname.replace(/\/$/,'');
          if (/^\/@[a-zA-Z0-9_.]{1,64}\/video\/[0-9]{12,24}$/.test(path)) paths.add(path);
        } catch {}
      };
      add(location.href);
      try { window.__doggygramPostPaths?.().forEach(add); } catch {}
      for (const a of document.querySelectorAll('a[href*="/video/"],link[rel="canonical"],meta[property="og:url"]')) add(a.href || a.content);
      try {
        const scope = JSON.parse(document.getElementById('__UNIVERSAL_DATA_FOR_REHYDRATION__')?.textContent || '{}').__DEFAULT_SCOPE__;
        for (const post of scope?.['webapp.foryou.video']?.itemList || []) {
          if (post.author?.uniqueId && post.id) add('/@'+post.author.uniqueId+'/video/'+post.id);
        }
      } catch {}
      // Some layouts use a player ID and a profile link instead of a post link.
      for (const video of document.querySelectorAll('video')) {
        const card = video.closest('article,[data-e2e="recommend-list-item-container"],[data-e2e="feed-item"]');
        if (!card) continue;
        const id = (video.closest('[id*="xgwrapper-"]')?.id || card.getAttribute('data-item-id') || '').match(/(?:^|xgwrapper-)(\d{12,24})$/)?.[1];
        const author = card.querySelector('a[href^="/@"],a[href^="https://www.tiktok.com/@"]')?.pathname?.split('/')[1];
        if (id && author) add('/'+author+'/video/'+id);
      }
      const gate = Array.from(document.querySelectorAll('#captcha_container, #captcha-verify-container, [id*="captcha-verify"], iframe[src*="captcha"], iframe[src*="verifycenter"]')).some(x => x.getBoundingClientRect().height > 0);
      return {paths:Array.from(paths).slice(0,40),gate,players:document.querySelectorAll('video').length};
    })()
    """#
}
