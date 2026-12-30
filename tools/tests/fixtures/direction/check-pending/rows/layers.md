# Aspect decisions

### architecture-and-stack#layers
- what: Let web use util
- why: The page needs the helper
- option: Allow the import - packages/web/uses.js
- option: Copy the helper - unverified
- where: packages/web/uses.js
- field: layers
- value: [{"name":"web","paths":["packages/web/**"],"imports":["util"]},{"name":"util","paths":["packages/util/**"],"imports":[]}]
