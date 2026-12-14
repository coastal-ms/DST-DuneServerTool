"""Add market items using the exported game's exchange category tree."""

import argparse
import json
import re
from pathlib import Path

DATA = Path(__file__).resolve().parents[2] / 'app' / 'data'
PLACEHOLDER = re.compile(r'\bplaceholder\b|(?:^|[^a-z0-9])(?:xx|ph|wip|debug|test|deprecated)(?:[^a-z0-9]|$)', re.I)
INTERNAL_ID = re.compile(r'^(?:test|debug|dev|npc|mtx)[_-]', re.I)
TAG_RULES = {1: any, 2: all, 3: lambda matches: not any(matches)}


def load(path):
    return json.loads(path.read_text(encoding='utf-8-sig'))


def matches(query, tags):
    if not query or not query.get('QueryTokenStream'):
        return True
    names = [tag['TagName'] for tag in query['TagDictionary']]
    stream = iter(query['QueryTokenStream'])
    version, has_expression = next(stream), next(stream)
    if version != 0:
        raise ValueError(f'Unsupported gameplay tag query version: {version}')

    def expression():
        op, count = next(stream), next(stream)
        if op in TAG_RULES:
            return TAG_RULES[op]([names[next(stream)] in tags for _ in range(count)])
        if op in (4, 5, 6):
            return TAG_RULES[op - 3]([expression() for _ in range(count)])
        raise ValueError(f'Unsupported gameplay tag query operator: {op}')

    result = expression() if has_expression else True
    if next(stream, None) is not None:
        raise ValueError('Unexpected trailing gameplay tag query tokens')
    return result


def matching_paths(categories, node, tags, path=()):
    if not matches(node.get('ItemFilter'), tags):
        return []
    children = []
    for index, child in enumerate(node.get('SubCategories', [])):
        name = Path(child['ObjectPath']).stem
        children.extend(matching_paths(categories, categories[name], tags, (*path, index)))
    return children or [path]


def exchange_category(categories, tags):
    expanded = {'.'.join(parts[:i]) for tag in tags
                for parts in [tag.split('.')] for i in range(1, len(parts) + 1)}
    paths = matching_paths(categories, categories['DA_ExchangeCategoryTree'], expanded)
    # A top-level match or competing filters do not identify a specific shelf.
    if len(paths) != 1 or not 2 <= len(paths[0]) <= 4:
        return None
    path = paths[0]
    return {'mask': sum(index << (8 * (3 - level)) for level, index in enumerate(path)),
            'depth': len(path)}


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('export_dir', type=Path, help='Directory with CDT_BaseItems and the exchange category asset exports')
    args = parser.parse_args()
    rows = next(export['Rows'] for export in load(args.export_dir / 'CDT_BaseItems.json')
                if export['Name'] == 'CDT_BaseItems')
    categories = {}
    for path in args.export_dir.glob('DA_*.json'):
        for export in load(path):
            if 'Properties' in export and export['Name'] == path.stem:
                categories[path.stem] = export['Properties']

    seed_path = DATA / 'gameplay-bot-mask-seed.json'
    data_path = DATA / 'gameplay-item-data.json'
    seed = load(seed_path)
    gameplay = load(data_path)
    rules = {key.lower(): value for key, value in gameplay['items'].items()}
    picker = {key.lower() for key in load(DATA / 'item-catalog.json')['items']}
    added = {}
    pricing = {}
    for template, row in rows.items():
        key = template.lower()
        static = row.get('StaticData') or {}
        tags = static.get('ItemTags', [])
        rule = rules.get(key)
        name = ((static.get('Name') or {}).get('SourceString') or '').strip()
        if (key in seed or key not in picker or not rule or rule.get('tradeable') is False
                or not name or PLACEHOLDER.search(name) or INTERNAL_ID.search(key)
                or row.get('bIsDeprecated') or static.get('bIsEnabled') is not True
                or 'Items.ExcludeFromExchange' in tags):
            continue
        category = exchange_category(categories, tags)
        if category is None:
            continue
        added[key] = category
        revisions = {}
        price = static.get('BaseBuyFromVendorPrice') or 0
        if price > 1 and not rule.get('vendor_price'):
            revisions['vendor_price'] = price
        for rarity in ('Unique', 'Rare', 'Common', 'Memento'):
            if f'Rarity.{rarity}' in tags and not rule.get('rarity'):
                revisions['rarity'] = rarity.lower()
                break
        if revisions:
            rule.update(revisions)
            pricing[key] = rule

    if added:
        seed.update(sorted(added.items()))
        seed_path.write_text(json.dumps(seed, separators=(',', ':')), encoding='utf-8')
    if pricing:
        # Item definitions use one compact JSON object per line in the catalog.
        original = data_path.read_bytes()
        item_line = re.compile(rb'^(    "(?:[^"\\]|\\.)+": )(\{.*\})(,?)(\r?)$', re.MULTILINE)
        updated_keys = set()

        def update_item(match):
            key = json.loads(match[1][4:-2]).lower()
            if key not in pricing:
                return match[0]
            updated_keys.add(key)
            rule = json.dumps(pricing[key], separators=(',', ':'), ensure_ascii=False)
            return match[1] + rule.encode('utf-8') + match[3] + match[4]

        updated = item_line.sub(update_item, original)
        if updated_keys != pricing.keys():
            raise ValueError('Could not locate every updated item in the catalog layout')
        data_path.write_bytes(updated)
    print(f'Added {len(added)} exchange templates; seed now covers {len(seed)}.')


if __name__ == '__main__':
    main()
