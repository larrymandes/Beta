import UIKit
import WebKit

struct ClipReply {
    let author: String
    let body: String
    let own: Bool
}

// Reuse the TikTok website's signed-in UI. Only explicit taps may post or change
// a relationship. Never retry a write when the result is ambiguous.
final class PawlyGramClipsSocial {
    weak var host: UIView?
    var verificationNeeded: ((WKWebView) -> Void)?
    private let store: WKWebsiteDataStore
    private var browser: WKWebView?
    private var token = UUID()
    private var timeout: DispatchWorkItem?
    private(set) var busy = false

    init(store: WKWebsiteDataStore) { self.store = store }

    func cancel() {
        token = UUID()
        timeout?.cancel()
        timeout = nil
        browser?.stopLoading()
        browser?.removeFromSuperview()
        browser = nil
        busy = false
    }

    private static let events = #"""
    (() => {
      if (location.origin !== 'https://www.tiktok.com' || !location.pathname.startsWith('/@')) return;
      const videoID=location.pathname.split('/video/')[1]?.split('/')[0];
      const rows = new Map(), sent = new Set(), ok = {};
      const route = value => {
        try {
          const u = new URL(value);
          if (u.origin !== location.origin) return '';
          const requested = u.searchParams.get('aweme_id') || u.searchParams.get('item_id');
          if (requested && videoID && requested !== videoID) return '';
          const key = u.pathname.replace(/\/$/,'');
          if (key==='/tiktok/v1/upvote/publish' || key==='/tiktok/v1/upvote/delete') {
            return requested===videoID && videoID ? key : '';
          }
          if (key==='/api/commit/item/digg' || key==='/api/commit/follow/user') {
            if (key.endsWith('/digg') && (!videoID || requested!==videoID)) return '';
            const type=u.searchParams.get('type');
            return type==='1' || type==='0' ? key+':'+type : '';
          }
          return ['/api/comment/list','/api/comment/publish'].includes(key) ? key : '';
        } catch { return ''; }
      };
      const save = (key,body) => {
        if (body?.status_code !== 0 && body?.statusCode !== 0) return;
        if (key==='/tiktok/v1/upvote/delete' && body.delete_result?.sync_delete_video===false)return;
        if (body.extra?.fatal_item_ids?.length)return;
        const publish = key === '/api/comment/publish';
        if (key === '/api/comment/list' || publish) {
          for (const c of (publish ? [body.comment] : body.comments || [])) {
            if (c?.aweme_id && videoID && String(c.aweme_id)!==videoID) continue;
            if (!c?.cid || typeof c.text !== 'string' || rows.size > 200) continue;
            const id = String(c.cid);
            if (publish) sent.add(id);
            rows.set(id,{body:c.text,author:c.user?.nickname || c.user?.unique_id || 'TikTok',own:sent.has(id)});
          }
        } else { ok[key] = (ok[key] || 0) + 1; }
      };
      Object.defineProperty(window,'__dgComments',{value:()=>Array.from(rows.values())});
      Object.defineProperty(window,'__dgCount',{value:key=>ok[key] || 0});
      const fetch0 = window.fetch;
      window.fetch = function(...args) {
        const response = fetch0.apply(this,args);
        response.then(r=>{
          const key=route(r.url);
          if (r.ok && key) return r.clone().json().then(body=>save(key,body));
        }).catch(()=>{});
        return response;
      };
      const send0 = XMLHttpRequest.prototype.send;
      XMLHttpRequest.prototype.send = function(...args) {
        this.addEventListener('load',function(){
          const key=route(this.responseURL);
          if (!key || this.status!==200) return;
          try { save(key,this.responseType==='json'?this.response:JSON.parse(this.responseText)); } catch {}
        },{once:true});
        return send0.apply(this,args);
      };
    })()
    """#

    private static let command = #"""
    const wait = ms=>new Promise(r=>setTimeout(r,ms));
    const find = async (test,n=25)=>{
      for(let i=0;i<n;++i) {
        const value=test(); if(value) return value;
        await wait(200);
      }
    };
    const fail = error=>({error:document.querySelector('[id*="captcha-verify"],#captcha_container,iframe[src*="captcha"]')?.getBoundingClientRect().height>0 ? 'Нужна проверка TikTok':error});
    const same = ()=>location.origin==='https://www.tiktok.com' && location.pathname.replace(/\/$/,'')===path;
    if (!same()) return fail('TikTok перенаправил на другую страницу');
    const visible=e=>!!e && e.getBoundingClientRect().height>0 && getComputedStyle(e).visibility!=='hidden';
    const gate=()=>[...document.querySelectorAll('#captcha_container,[id*="captcha-verify"],iframe[src*="captcha"],iframe[src*="verifycenter"]')].some(visible);
    if(gate())return fail('Нужна проверка TikTok');
    const card=()=>{
      const candidates=[...document.querySelectorAll('article,[data-e2e="feed-item"],[data-e2e="recommend-list-item-container"]')];
      return candidates.find(e=>e.querySelector('[id*="'+postId+'"],a[href*="/video/'+postId+'"]')) ||
        candidates.find(e=>e.querySelector('a[href="/@'+author+'"]') && e.querySelector('video'));
    };
    const labels={
      like:/^(поставить лайк|убрать лайк|снять лайк|like video|unlike video|like\b|unlike\b)/i,
      comment:/^(прочитать или оставить комментарии|read or add comments|comment on|comments?:|комментарии:)/i,
      share:/^(поделиться видео|share video|share post|share\b)/i
    };
    const q=kind=>{
      if(!same() || gate())return null;
      const owner=card();
      const scope=owner || document;
      const matches=[...scope.querySelectorAll('[data-e2e="'+kind+'-icon"],[data-e2e="browse-'+kind+'-icon"],[data-e2e="'+kind+'-button"],[aria-label]')]
        .filter(e=>visible(e) && (labels[kind].test(e.getAttribute('aria-label')||'') ||
          new RegExp('^(browse-)?'+kind+'-(icon|button)$').test(e.dataset.e2e||'')))
        .filter(e=>!e.closest('[data-e2e="comment-item"],[data-e2e="comment-level-1"]'));
      const buttons=[...new Set(matches.map(e=>e.closest('[aria-pressed]') || e.closest('[role="button"][aria-label]') || e))];
      if(buttons.length===1)return buttons[0];
      const active=buttons.filter(e=>{
        const r=e.getBoundingClientRect();
        return r.top>=0 && r.bottom<=innerHeight && r.left>=0 && r.right<=innerWidth;
      });
      return active.length===1 ? active[0] : null;
    };
    const count = key=>window.__dgCount?.(key)||0;
    if (op==='follow') {
      const profileButton=()=>document.querySelector('[data-e2e="follow-button"],[data-e2e="follow-button-user-profile"],[data-e2e="unfollow-button"],[data-e2e="user-follow-button"]') ||
        [...document.querySelectorAll('main header button')].find(e=>/^(follow|following|подписаться|вы подписаны|отписаться)$/i.test(e.innerText.trim()));
      const button=await find(profileButton);
      if (!button || !same() || document.querySelector('[data-e2e="edit-profile-entrance"]')) return fail('Кнопка подписки недоступна');
      const state=()=>{
        const el=profileButton();
        if(!el)return null;
        const label=(el.textContent || el.getAttribute('aria-label') || '').trim().toLowerCase();
        if (el.dataset.e2e==='unfollow-button' || /^(following|unfollow|friends|подписки|вы подписаны|отписаться|друзья)$/.test(label)) return true;
        if (/^(follow|follow back|подписаться|подписаться в ответ)$/.test(label)) return false;
        return null;
      };
      const before=state();
      if(before===null)return fail('Не удалось проверить подписку');
      if(before===desired)return {value:before};
      const key='/api/commit/follow/user:'+(desired?'1':'0'), beforeCount=count(key);
      button.click();
      const confirmation=await find(()=>document.querySelector('[data-e2e="unfollow-confirm-button"]'),4);
      if(!desired && confirmation && same())confirmation.click();
      if(await find(()=>same() && count(key)>beforeCount && state()===desired))return {value:desired};
      return fail('TikTok не подтвердил изменение подписки');
    }
    if(op==='like'){
      const button=await find(()=>q('like'));
      if(!button || !same())return fail('Лайк недоступен для этого ролика');
      const state=()=>{
        const e=q('like'); if(!e)return null;
        const pressed=e.getAttribute('aria-pressed');
        if(['true','false'].includes(pressed))return pressed==='true';
        if(/^(убрать лайк|снять лайк|unlike)/i.test(e.getAttribute('aria-label')||''))return true;
        const svg=e.querySelector('svg path,svg');
        if(!svg)return null;
        const rgb=getComputedStyle(svg).fill.match(/\d+/g)?.map(Number);
        if(!rgb || rgb.length<3)return null;
        if(rgb[0]>180 && rgb[1]<120)return true;
        return Math.abs(rgb[0]-rgb[1])<10 ? false : null;
      };
      const previous=state();
      if(previous===null)return fail('Не удалось проверить лайк');
      if(previous===desired)return {value:desired};
      const key='/api/commit/item/digg:'+(desired?'1':'0'), before=count(key);
      (button.querySelector('button')||button).click();
      if(await find(()=>same() && count(key)>before && state()===desired))return {value:desired,changed:true};
      return fail('TikTok не подтвердил лайк');
    }
    if(op==='repost'){
      const share=await find(()=>q('share'));
      if(!share || !same())return fail('Для этого ролика репост недоступен');
      (share.querySelector('button')||share).click();
      const label=e=>(e.innerText || e.getAttribute('aria-label') || '').trim();
      const copySibling=e=>[e.parentElement,e.parentElement?.parentElement,e.parentElement?.parentElement?.parentElement].some(node=>
        node && node.innerText?.split('\n').some(x=>/^(copy|копировать|копировать ссылку)$/i.test(x.trim())));
      const remove=/^(удалить репост|отменить репост|убрать репост|remove repost|undo repost)$/i;
      const add=/^(репост|сделать репост|repost)$/i;
      const button=await find(()=>[...document.querySelectorAll('[data-e2e*="repost"],[role="menuitem"],button,span,p,div')]
        .find(e=>e.childElementCount<=2 && e.textContent.length<50 &&
          (add.test(label(e)) || remove.test(label(e))) && visible(e) && !e.closest('[data-e2e="comment-item"],[contenteditable]') &&
          (e.closest('[role="dialog"],[role="menu"],[class*="Share"],[class*="Repost"],[data-e2e*="repost"]') || copySibling(e))));
      if(!button || !same() || gate())return fail('TikTok не предложил репост');
      if(remove.test(label(button))===desired)return {ok:true};
      const confirmed=()=>count('/tiktok/v1/upvote/'+(desired?'publish':'delete'));
      const before=confirmed();
      button.click();
      const verified=()=>[...document.querySelectorAll('[role="status"],[role="alert"],[class*="Toast"]')].some(e=>
        visible(e) && (desired ? /^(вы сделали репост|репост опубликован|reposted|you reposted)/i : /^(репост удален|репост удалён|репост отменен|repost removed)/i).test(label(e)));
      return await find(()=>same() && (confirmed()>before || verified())) ? {ok:true} : fail('TikTok не подтвердил репост');
    }
    const input=()=>[...document.querySelectorAll('[data-e2e*="comment"] [contenteditable=true],[data-e2e="comment-text"][contenteditable=true],[class*="Comment"] [contenteditable=true],[contenteditable=true][role=textbox]')].find(e=>visible(e)&&!e.closest('[role="search"],[class*="Search"]'));
    const rows=()=>window.__dgComments?.()||[];
    if(!input() && !rows().length){
      const button=await find(()=>[...document.querySelectorAll('button,[role=tab]')].find(e=>visible(e)&&/^(комментарии|comments)$/i.test(e.innerText.trim()))||q('comment'));
      if(!button || !same() || gate())return fail('Комментарии недоступны');
      (button.querySelector('button')||button).click();
    }
    if(op==='send'){
      const field=await find(input);
      if(!field || !same())return fail('TikTok не разрешил комментирование');
      if(field.innerText.trim())return fail('В TikTok остался черновик');
      field.focus();
      document.execCommand('insertText',false,body);
      await wait(300);
      const send=document.querySelector('[data-e2e="comment-post"],[data-e2e="comment-post-button"]') ||
        [...(field.closest('[class*="CommentInput"],[class*="CommentBottom"]')?.querySelectorAll('button,[role=button]')||[])].find(e=>/^(опубликовать|отправить|post|send)$/i.test((e.innerText||e.getAttribute('aria-label')||'').trim()));
      if(!same() || gate() || !send || send.disabled || field.innerText.trim()!==body || send.getAttribute('aria-disabled')==='true')return fail('Не удалось подготовить комментарий');
      const before=rows().filter(x=>x.own && x.body===body).length;
      send.click();
      if(!await find(()=>rows().filter(x=>x.own&&x.body===body).length>before,35))return fail('TikTok не подтвердил отправку. Проверьте перед повтором');
    } else {
      await find(()=>rows().length || gate() || document.querySelector('[data-e2e="comment-level-1"]'),30);
      if(gate())return fail('Нужна проверка TikTok');
    }
    if (!rows().length) {
      const shown = [...document.querySelectorAll('[data-e2e="comment-level-1"]')].map(e=>({
        body:e.innerText,author:e.closest('[data-e2e="comment-item"]')?.querySelector('a[href^="/@"]')?.innerText || 'TikTok',own:false
      }));
      if (shown.length) return {rows:shown};
      if (!input()) return fail('Не удалось загрузить комментарии');
    }
    return {rows:[...rows().filter(x=>x.own).reverse(),...rows().filter(x=>!x.own)]};
    """#

    func perform(_ op: String, clip: PawlyGramClip, desired: Bool = false, body: String = "", completion: @escaping ([String: Any]) -> Void) {
        guard !busy else { completion(["error": "Дождитесь ответа TikTok"]); return }
        busy = true
        let id = token
        let base = op == "follow" ? "https://www.tiktok.com/@" + clip.handle : clip.link.absoluteString
        let url = URL(string: base + "?lang=ru-RU")!
        let path = "/@" + clip.handle + (op == "follow" ? "" : "/video/" + clip.id)
        let reuse = op == "send" && browser?.url?.path == path
        let web: WKWebView
        if reuse, let existing = browser {
            web = existing
        } else {
            browser?.removeFromSuperview()
            let config = WKWebViewConfiguration()
            config.websiteDataStore = store
            config.defaultWebpagePreferences.preferredContentMode = .desktop
            config.allowsInlineMediaPlayback = true
            config.mediaTypesRequiringUserActionForPlayback = .all
            config.userContentController.addUserScript(WKUserScript(source: Self.events, injectionTime: .atDocumentStart, forMainFrameOnly: true))
            web = WKWebView(frame: CGRect(x: 0, y: 0, width: 1100, height: 850), configuration: config)
            web.isUserInteractionEnabled = false
            web.accessibilityElementsHidden = true
            host?.insertSubview(web, at: 0)
            browser = web
            web.load(URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 12))
        }
        let finish: ([String: Any]) -> Void = { [weak self] result in
            guard let self, self.token == id, self.busy else { return }
            self.timeout?.cancel()
            self.timeout = nil
            self.busy = false
            self.token = UUID()
            if result["error"] as? String == "Нужна проверка TikTok", let verify = self.verificationNeeded {
                self.browser = nil
                web.removeFromSuperview()
                verify(web)
            } else if op != "comments" && op != "send" { self.cancel() }
            completion(result)
        }
        let deadline = DispatchWorkItem { finish(["error": "Нет ответа от TikTok"]) }
        timeout = deadline
        DispatchQueue.main.asyncAfter(deadline: .now()+25, execute: deadline)
        let args: [String: Any] = ["path": path, "postId": clip.id, "author": clip.handle, "op": op, "desired": desired, "body": body]
        func run() {
            guard self.token == id, self.busy else { return }
            if web.url == nil || (web.isLoading && web.estimatedProgress < 0.5) {
                DispatchQueue.main.asyncAfter(deadline: .now()+0.25) { run() }
                return
            }
            web.callAsyncJavaScript(Self.command, arguments: args, in: nil, in: .page) { result in
                let value = (try? result.get()) as? [String: Any]
                finish(value ?? ["error": "Действие недоступно в TikTok"])
            }
        }
        DispatchQueue.main.asyncAfter(deadline: .now()+0.25) { run() }
    }
}

func clipVerification(_ web: WKWebView, done: @escaping () -> Void) -> UIViewController {
    let controller = UIViewController()
    controller.title = "Проверка TikTok"
    web.isUserInteractionEnabled = true
    web.accessibilityElementsHidden = false
    web.frame = controller.view.bounds
    web.autoresizingMask = [.flexibleWidth, .flexibleHeight]
    controller.view.addSubview(web)
    let nav = UINavigationController(rootViewController: controller)
    controller.navigationItem.rightBarButtonItem = UIBarButtonItem(systemItem: .done, primaryAction: UIAction { [weak nav] _ in
        nav?.dismiss(animated: true, completion: done)
    })
    return nav
}

final class PawlyGramClipComments: UIViewController, UITableViewDataSource, UITextFieldDelegate {
    private let social: PawlyGramClipsSocial
    private let clip: PawlyGramClip
    private let table = UITableView(frame: .zero, style: .plain)
    private let entry = UITextField()
    private let send = UIButton(type: .system)
    private let status = UILabel()
    private var replies: [ClipReply] = []
    private var posting = false
    private var verificationPresented = false

    init(social: PawlyGramClipsSocial, clip: PawlyGramClip) {
        self.social = social
        self.clip = clip
        super.init(nibName: nil, bundle: nil)
        title = "Комментарии"
    }

    required init?(coder: NSCoder) { return nil }

    override func viewDidLoad() {
        super.viewDidLoad()
        navigationItem.rightBarButtonItem = UIBarButtonItem(systemItem: .close, primaryAction: UIAction { [weak self] _ in
            self?.dismiss(animated: true)
        })
        view.backgroundColor = .systemBackground
        table.dataSource = self
        table.separatorStyle = .none
        table.keyboardDismissMode = .interactive
        table.allowsSelection = false
        table.rowHeight = UITableView.automaticDimension
        table.estimatedRowHeight = 65
        entry.delegate = self
        entry.placeholder = "Комментарий в TikTok"
        entry.backgroundColor = .secondarySystemBackground
        entry.layer.cornerRadius = 19
        entry.leftView = UIView(frame: CGRect(x: 0, y: 0, width: 14, height: 1))
        entry.leftViewMode = .always
        entry.returnKeyType = .send
        send.backgroundColor = .systemBlue
        send.layer.cornerRadius = 21
        send.tintColor = .white
        send.imageView?.contentMode = .scaleAspectFit
        send.setImage(UIImage(systemName: "paperplane.fill", withConfiguration: UIImage.SymbolConfiguration(pointSize: 19, weight: .semibold)), for: .normal)
        send.accessibilityLabel = "Опубликовать в TikTok"
        send.addTarget(self, action: #selector(submit), for: .touchUpInside)
        status.textColor = .secondaryLabel
        status.numberOfLines = 0
        status.font = .systemFont(ofSize: 14)
        status.textAlignment = .center
        let compose = UIStackView(arrangedSubviews: [entry,send])
        compose.alignment = .center
        compose.spacing = 8
        let stack = UIStackView(arrangedSubviews: [table,status,compose])
        stack.axis = .vertical
        stack.spacing = 8
        stack.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(stack)
        NSLayoutConstraint.activate([
            stack.topAnchor.constraint(equalTo: view.safeAreaLayoutGuide.topAnchor),
            stack.leadingAnchor.constraint(equalTo: view.leadingAnchor, constant: 12),
            stack.trailingAnchor.constraint(equalTo: view.trailingAnchor, constant: -12),
            stack.bottomAnchor.constraint(equalTo: view.keyboardLayoutGuide.topAnchor, constant: -8),
            compose.heightAnchor.constraint(equalToConstant: 44),
            entry.heightAnchor.constraint(equalToConstant: 40),
            send.widthAnchor.constraint(equalToConstant: 42),
            send.heightAnchor.constraint(equalTo: send.widthAnchor)
        ])
        social.verificationNeeded = { [weak self] web in
            guard let self else { return }
            guard !self.verificationPresented else { return }
            self.verificationPresented = true
            self.present(clipVerification(web) { [weak self] in self?.load(body: nil) }, animated: true)
        }
        load(body: nil)
    }

    override func viewDidDisappear(_ animated: Bool) {
        super.viewDidDisappear(animated)
        social.cancel()
    }

    func textFieldShouldReturn(_ textField: UITextField) -> Bool {
        submit()
        return false
    }

    @objc private func submit() {
        let body = (entry.text ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        guard !body.isEmpty, !posting, !social.busy else { return }
        load(body: body)
    }

    private func load(body: String?) {
        posting = body != nil
        entry.isEnabled = !posting
        send.isEnabled = false
        status.text = posting ? "Публикация…" : "Загрузка комментариев…"
        social.perform(posting ? "send" : "comments", clip: clip, body: body ?? "") { [weak self] result in
            guard let self else { return }
            self.entry.isEnabled = true
            self.send.isEnabled = true
            self.posting = false
            if let error = result["error"] as? String {
                self.status.text = error
                return
            }
            let rows = result["rows"] as? [[String:Any]] ?? []
            self.replies = rows.compactMap { row -> ClipReply? in
                guard let author = row["author"] as? String, let text = row["body"] as? String else { return nil }
                return ClipReply(author: author, body: text, own: row["own"] as? Bool ?? false)
            }
            self.status.text = self.replies.isEmpty ? "Комментариев пока нет" : nil
            if body != nil { self.entry.text = nil }
            self.table.reloadData()
            if !self.replies.isEmpty { self.table.scrollToRow(at: IndexPath(row: 0, section: 0), at: .top, animated: false) }
        }
    }

    func tableView(_ tableView: UITableView, numberOfRowsInSection section: Int) -> Int { replies.count }

    func tableView(_ tableView: UITableView, cellForRowAt indexPath: IndexPath) -> UITableViewCell {
        let cell = tableView.dequeueReusableCell(withIdentifier: "Comment") ?? UITableViewCell(style: .subtitle, reuseIdentifier: "Comment")
        let row = replies[indexPath.row]
        var content = UIListContentConfiguration.subtitleCell()
        content.text = row.own ? row.author + " · Вы" : row.author
        content.textProperties.color = row.own ? .systemBlue : .secondaryLabel
        content.textProperties.font = .systemFont(ofSize: 13, weight: .semibold)
        content.secondaryText = row.body
        content.secondaryTextProperties.font = .systemFont(ofSize: 16)
        content.secondaryTextProperties.numberOfLines = 0
        content.textToSecondaryTextVerticalPadding = 4
        cell.contentConfiguration = content
        return cell
    }
}
