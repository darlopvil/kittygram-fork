// @license magnet:?xt=urn:btih:0b31508aeb0634b347b8270c7bee4d411b5d4109&dn=agpl-3.0.txt AGPL-3.0
// Kittygram: load the next page of comments without reloading the post.
// Without JavaScript, or if anything goes wrong, the "Next page" link simply
// loads the post page with the next cursor, as before.
(function () {
    "use strict";

    var link = document.querySelector(".post-page .comments > .next-button");
    if (!link || !window.fetch || !window.DOMParser) {
        return;
    }

    var loading = false;

    function childrenOf(parent, tagName) {
        return Array.prototype.filter.call(parent.children, function (child) {
            return child.tagName === tagName;
        });
    }

    link.addEventListener("click", function (event) {
        event.preventDefault();
        if (loading) {
            return;
        }
        loading = true;

        var url = link.getAttribute("href");
        fetch(url, { credentials: "same-origin" })
            .then(function (response) {
                if (!response.ok) {
                    throw new Error("HTTP " + response.status);
                }
                return response.text();
            })
            .then(function (html) {
                var page = new DOMParser().parseFromString(html, "text/html");
                var comments = page.querySelector(".post-page .comments");
                var articles = comments ? childrenOf(comments, "ARTICLE") : [];
                if (articles.length === 0) {
                    throw new Error("no comments in the next page");
                }

                articles.forEach(function (article) {
                    link.parentNode.insertBefore(document.importNode(article, true), link);
                });

                var next = childrenOf(comments, "A").filter(function (a) {
                    return a.classList.contains("next-button");
                })[0];
                if (next) {
                    link.setAttribute("href", next.getAttribute("href"));
                    loading = false;
                } else {
                    link.remove();
                }
            })
            .catch(function () {
                // Fall back to the plain link: the page shows what went wrong.
                window.location.href = url;
            });
    });
})();
// @license-end
