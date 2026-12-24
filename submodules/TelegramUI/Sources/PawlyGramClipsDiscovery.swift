import Foundation

// Only public post paths and reaction flags leave the page. Do not copy request headers, cookies,
// signed media URLs or account data into the native feed.
enum PawlyGramClipsDiscovery {
    static let observe = #"""
    (() => {
      if (location.protocol !== 'https:' ||
          !['www.tiktok.com','m.tiktok.com','tiktok.com'].includes(location.hostname) ||
          !/^\/(?:(?:foryou|for-you)|@[a-zA-Z0-9_.]+)?\/?$/.test(location.pathname)) return;
      const onFeed = () => /^\/(?:foryou|for-you)?\/?$/.test(location.pathname);
      const paths = new Set();
      const likes = new Set();
      const flags = new Map();
      const accept = (body,kind) => {
        if (kind==='liked' ? !location.pathname.startsWith('/@') : !onFeed()) return;
        const output = kind==='liked' ? likes : paths;
        for (const item of (body?.itemList || body?.item_list || []).slice(0,40)) {
          const post = item?.itemStruct || item;
          if (!post?.video || post.isAd || post.imagePost || post.privateItem ||
              post.isProhibited || post.author?.isEmbedBanned) continue;
          const name = post.author?.uniqueId || post.author?.unique_id;
          const id = post.id || post.aweme_id;
          if (typeof name === 'string' && typeof id === 'string' &&
              /^[a-zA-Z0-9_.]{1,64}$/.test(name) && /^\d{12,24}$/.test(id)) {
            output.add('/@' + name + '/video/' + id);
            if(kind==='forYou')flags.set(id, {liked:post.digged===true,following:post.author.following===true || [1,2].includes(post.author.relation)});

          }
          if (output.size >= (kind==='liked'?300:40)) break;
        }
      };
      const feed = value => {
        try {
          const u = new URL(value);
          const local = u.protocol === 'https:' && ['www.tiktok.com','m.tiktok.com','tiktok.com'].includes(u.hostname);
          if (!local || u.searchParams.get('user_is_login')==='false') return false;
          if (/^\/api\/favorite\/item_list\/?$/.test(u.pathname)) return 'liked';
          return /^\/api\/(?:recommend|foryou)\/item_list\/?$/.test(u.pathname) && 'forYou';
        } catch { return false; }
      };
      Object.defineProperty(window,'__pawlygramPostPaths',{value:(discard = false)=>{
        if (discard) { paths.clear(); flags.clear(); }
        return Array.from(paths);
      }});
      Object.defineProperty(window,'__pawlyLikedPaths',{value:()=>Array.from(likes)});
      Object.defineProperty(window,'__pawlyFlags',{value:()=>Object.fromEntries(flags)});
      const originalFetch = window.fetch;
      window.fetch = function(...args) {
        const promise = originalFetch.apply(this,args);
        promise.then(response => {
          if (response.ok && feed(response.url)) return response.clone().json().then(body=>accept(body,feed(response.url)));
        }).catch(()=>{});
        return promise;
      };
      const send = XMLHttpRequest.prototype.send;
      XMLHttpRequest.prototype.send = function(...args) {
        this.addEventListener('load',function() {
          if (this.status !== 200 || !feed(this.responseURL)) return;
          try { accept(this.responseType === 'json' ? this.response : JSON.parse(this.responseText),feed(this.responseURL)); } catch {}
        },{once:true});
        return send.apply(this,args);
      };
    })()
    """#

    static let snapshot = #"""
    (() => {
      // A guest feed uses the same endpoints. Wait for the account UI before
      // accepting the ordered response, even if it arrived before hydration.
      const visible = el => el.getBoundingClientRect().height > 0;
      const guest = Array.from(document.querySelectorAll('[data-e2e="top-login-button"],[data-e2e="nav-login-button"]')).some(visible);
      const profile = document.querySelector('a[data-e2e="nav-profile"]');
      const signedIn = !guest && (!!document.querySelector('[data-e2e="profile-icon"]') ||
        !!(profile && profile.origin === location.origin && /^\/@[a-zA-Z0-9_.]{1,64}\/?$/.test(profile.pathname)));
      const onFeed = /^\/(?:foryou|for-you)?\/?$/.test(location.pathname);
      const gate = Array.from(document.querySelectorAll('#captcha_container, #captcha-verify-container, [id*="captcha-verify"], iframe[src*="captcha"], iframe[src*="verifycenter"]')).some(x => x.getBoundingClientRect().height > 0);
      const posts = window.__pawlygramPostPaths?.(guest || !onFeed || (gate && !signedIn)) || [];
      const paths = signedIn && onFeed && !gate ? posts : [];
      const flags=paths.length ? window.__pawlyFlags?.() || {} : {};
      return {paths:paths.slice(0,40),gate,signedIn,guest,flags};
    })()
    """#
}
