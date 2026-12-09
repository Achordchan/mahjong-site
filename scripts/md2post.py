#!/usr/bin/env python3
"""Convert a finished guide (markdown with YAML-ish frontmatter) into the files
scripts/import-content.php reads: content/posts/<slug>.html and <slug>.json.

Usage: python3 scripts/md2post.py <draft.md> <hero image> [--category Guides]
Needs: pip install markdown pillow
"""
import json, re, sys, pathlib
import markdown
from PIL import Image

src = pathlib.Path(sys.argv[1])
hero = pathlib.Path(sys.argv[2])
category = sys.argv[sys.argv.index('--category') + 1] if '--category' in sys.argv else 'Guides'
out = pathlib.Path(__file__).resolve().parent.parent / 'content' / 'posts'
out.mkdir(parents=True, exist_ok=True)

text = src.read_text()
m = re.match(r'^---\n(.*?)\n---\n', text, re.S)
fm = {}
for line in m.group(1).splitlines():
    k, _, v = line.partition(':')
    v = v.strip()
    fm[k.strip()] = json.loads(v) if v.startswith(('"', '[')) else v
body_md = text[m.end():]

html = markdown.markdown(body_md, extensions=['tables', 'attr_list', 'toc'], output_format='html')
# Key Takeaways blockquote -> styled aside.
html = re.sub(r'<blockquote>\s*<p><strong>Key Takeaways</strong></p>(.*?)</blockquote>',
              r'<aside class="key-takeaways"><p class="key-takeaways-title">Key takeaways</p>\1</aside>', html, flags=re.S)
html = html.replace('<table>', '<div class="table-wrap"><table>').replace('</table>', '</table></div>')
# Charts: one line each, so WordPress's wpautop cannot put <p>/<br> inside the SVG.
def _flatten(m):
    fig = re.sub(r'<style>.*?</style>', '', m.group(0), flags=re.S)
    return re.sub(r'>\s+<', '><', ' '.join(fig.split()))
html = re.sub(r'<figure class="blog-chart">.*?</figure>', _flatten, html, flags=re.S)
# Inline images: drafts reference img/<file> (a local copy for preview); the site serves the same
# file from the media library, so point at /wp-content/uploads/<file> and add size + lazy loading.
def _img(m):
    before, name = m.group(1), m.group(2)
    local = src.parent / 'img' / name
    attrs = ''
    if local.exists():
        w, h = Image.open(local).size
        attrs = f' width="{w}" height="{h}"'
    return f'<img {before}{attrs.strip()} loading="lazy" decoding="async" src="/wp-content/uploads/{name}"'.replace('  ', ' ')
html = re.sub(r'<img ([^>]*?)src="img/([^"]+)"', _img, html)
# Internal links stay relative so they work on any host.
html = html.replace('href="https://tilegather.com/', 'href="/')

slug = fm.get('slug') or src.stem
img_name = f'{slug}.webp'
im = Image.open(hero).convert('RGB')
if im.width > 1600:
    im = im.resize((1600, round(im.height * 1600 / im.width)), Image.LANCZOS)
im.save(out / img_name, 'WEBP', quality=80, method=6)

meta = {
    'title': fm['title'].replace(' (2026)', ''),
    'seo_title': fm['title'],
    'meta_description': fm['description'],
    'excerpt': fm['description'],
    'focus_keyword': (fm.get('tags') or [''])[0],
    'category': category,
    'date': fm.get('date', ''),
    'image': img_name,
    'image_alt': fm.get('og_image_alt', ''),
}
(out / f'{slug}.html').write_text(html.strip() + '\n')
(out / f'{slug}.json').write_text(json.dumps(meta, indent=2, ensure_ascii=False) + '\n')
print(f'wrote {out}/{slug}.html, {slug}.json, {img_name}')
