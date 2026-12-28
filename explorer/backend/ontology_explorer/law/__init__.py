"""Dutch and European law, read from the official open-data services.

store    its own database (<explorer>_law): schema and engine
refs     how a provision is named: BWBR0005537/6:7/1/a@2026-12-28, 32016R0679/15/1/a, "Awb 6:7"
net      polite downloads (few at a time, retries, a pause between calls to the courts' service)
bwb      Dutch regulations (Basiswettenbestand): manifest, versions, XML to articles
eu       EU acts (Publications Office Cellar): versions, Formex or HTML to articles
cases    court decisions (Rechtspraak Open Data) and the articles they cite
importer what to load, and keeping it current; also the command line behind `scripts/explorer law`
query    looking things up: an article on a date, its history, differences, search, checks, decisions
"""
