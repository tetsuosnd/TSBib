import Foundation

/// A bookmark in any browser that hands the open page to TSBib: `tsbib://add?url=…&doi=…&arxiv=…`.
public enum BrowserButton {
    public static let scheme = "tsbib"

    /// Journals name the DOI and arXiv number of a paper in the head of its page.
    static let query = """
        (function(){function m(n){for(var i=0;i<n.length;i++){var e=document.querySelector('meta[name="'+n[i]+'" i],meta[property="'+n[i]+'" i]');if(e&&e.content)return e.content}return ''}\
        return 'url='+encodeURIComponent(location.href)+'&doi='+encodeURIComponent(m(['citation_doi','prism.doi','bepress_citation_doi','dc.identifier']))+'&arxiv='+encodeURIComponent(m(['citation_arxiv_id']))})()
        """
    public static let bookmark = "javascript:void(location.href='\(scheme)://add?'+\(query))"

    /// The paper such an address stands for. Nothing but a number is ever taken from it, so that a
    /// page cannot make TSBib do anything else.
    public static func reference(from address: URL) -> Reference? {
        guard address.scheme?.lowercased() == scheme, address.host()?.lowercased() == "add",
              let items = URLComponents(url: address, resolvingAgainstBaseURL: false)?.queryItems else { return nil }
        func value(_ name: String) -> Reference? {
            items.first { $0.name == name }?.value.flatMap { $0.count < 4000 ? Reference.one($0.trimmingCharacters(in: .whitespacesAndNewlines)) : nil }
        }
        let page = value("url"), doi = value("doi")
        // INSPIRE and arXiv say in the address which paper it is; elsewhere the page knows better.
        switch page { case .inspire, .arxiv: return page; default: break }
        if case .arxiv = doi { return doi }
        if case .doi = doi { return doi }
        if let a = value("arxiv"), case .arxiv = a { return a }
        return page
    }

    /// Page from which the bookmark is dragged into the browser's bookmarks bar.
    public static var setupPage: String {
        let link = bookmark.replacingOccurrences(of: "&", with: "&amp;").replacingOccurrences(of: "\"", with: "&quot;").replacingOccurrences(of: "<", with: "&lt;")
        return """
            <!DOCTYPE html><html lang="ja"><head><meta charset="utf-8"><title>TSBib：ブラウザのボタン</title>
            <style>body{font:16px/1.8 -apple-system,sans-serif;max-width:42em;margin:3em auto;padding:0 1em;color-scheme:light dark}
            a.button{display:inline-block;background:#24529f;color:#fff;padding:.4em 1.2em;border-radius:8px;text-decoration:none;font-weight:600}
            textarea{width:100%;height:7em;font:12px monospace}</style></head><body>
            <h1>ブラウザのボタン</h1>
            <p>下のボタンを、ブックマークバー（Safari では「お気に入りバー」）へ<strong>ドラッグ</strong>してください。</p>
            <p><a class="button" href="\(link)">TSBib に追加</a></p>
            <p>バーが出ていなければ、⇧⌘B で表示できます。</p>
            <h2>使い方</h2>
            <p>INSPIRE・arXiv・出版社の<strong>論文のページ</strong>を開き、バーの「TSBib に追加」を押します。
            「TSBib を開きますか」と聞かれたら許可してください。</p>
            <h2>ドラッグできないとき</h2>
            <p>どこかのページをブックマークしてから、そのアドレスを次の内容に書き換えてください。</p>
            <textarea readonly onclick="this.select()">\(link)</textarea>
            </body></html>
            """
    }
}
