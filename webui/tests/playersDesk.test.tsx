import { act, cleanup, fireEvent, render, screen, waitFor, within } from '@testing-library/react'
import { afterEach, beforeEach, describe, expect, it, vi } from 'vitest'
import { PlayersTab } from '../src/pages/gameplay/PlayersTab'
import { getPlayers, getPlayerSummary, getPlayerStats, giveSolari, deleteAccount, unlockTestingStations, grantAllSkills, getTrainerCatalog, getTrainerStatus, getContracts, completeContract, applyProgressionPreset, type Player } from '../src/api/gameplay'
import { getPlayerActionTools } from '../src/pages/gameplay/players/sections'
import { playerToolHome } from '../src/pages/gameplay/players/PlayerManagement'
import { COMMAND_DECK_KEY } from '../src/hooks/useCommandDeck'
import { getItemCatalog, getItemPackages, giveItems, saveItemPackage, type ItemPackage } from '../src/api/gameplay'

vi.mock('../src/pages/gameplay/players/coriolis', () => ({ CoriolisAdmin: () => <div>Existing lifecycle controls</div> }))
vi.mock('../src/pages/gameplay/players/base-water', () => ({ BaseWaterAdmin: () => <div>Existing water controls</div> }))
vi.mock('../src/api/gameplay', async importOriginal => ({
  ...await importOriginal<typeof import('../src/api/gameplay')>(),
  getPlayers: vi.fn(), getPlayerSummary: vi.fn(), getPlayerStats: vi.fn(), giveSolari: vi.fn(), deleteAccount: vi.fn(), unlockTestingStations: vi.fn(), grantAllSkills: vi.fn(), getTrainerCatalog: vi.fn(), getTrainerStatus: vi.fn(),
  getContracts: vi.fn(), completeContract: vi.fn(), applyProgressionPreset: vi.fn(),
  getItemCatalog: vi.fn(), getItemPackages: vi.fn(), giveItems: vi.fn(), saveItemPackage: vi.fn(),
}))
const players: Player[] = [
  { id: 41, account_id: 51, controller_id: 61, name: 'Aster', class: 'Mentat', map: 'Survival_1', faction_id: 1, faction_name: 'Atreides', online_status: 'Offline' },
  { id: 42, account_id: 52, controller_id: 62, name: 'Beryl', class: 'Trooper', map: 'DeepDesert_1', faction_id: 2, faction_name: 'Harkonnen', online_status: 'Online' },
]
beforeEach(() => {
  localStorage.clear()
  localStorage.setItem(COMMAND_DECK_KEY, '1')
  vi.stubGlobal('matchMedia', () => ({ matches: false, addEventListener() {}, removeEventListener() {} }))
  vi.mocked(getPlayers).mockResolvedValue({ source: 'live', players })
  vi.mocked(getPlayerSummary).mockResolvedValue({ source: 'live', totals: { players: 2, online: 1, factions: 2 }, by_faction: [], by_map: [] })
  vi.mocked(getPlayerStats).mockImplementation(async id => {
    const player = players.find(item => item.id === id)!
    return { source: 'live', stats: {
      pawn_id: player.id, account_id: player.account_id, controller_id: player.controller_id, character_name: player.name,
      class: player.class, map: player.map, online_status: player.online_status, last_seen: '2026-09-01T12:00:00Z',
      faction_id: player.faction_id, faction_name: player.faction_name, solaris: 100, scrip: 50, total_currency: 150,
    } }
  })
  vi.mocked(giveSolari).mockResolvedValue({ ok: true, message: 'Solari granted.' })
})
afterEach(() => { cleanup(); vi.useRealTimers(); vi.clearAllMocks(); vi.restoreAllMocks(); vi.unstubAllGlobals(); localStorage.clear() })


async function selectPlayer() {
  render(<PlayersTab />)
  fireEvent.click(await screen.findByRole('button', {name: 'Inspect Aster (41)'}))
  await screen.findByRole('region', {name: 'Character snapshot'})
}
async function findTool(query: string, label: RegExp) {
  fireEvent.change(screen.getByRole('searchbox', {name: 'Find a player tool'}), {target: {value: query}})
  fireEvent.click(within(screen.getByRole('region', {name: 'Player tool search results'})).getByRole('button', {name: label}))
  return screen.getByRole('region', {name: 'Player tools'})
}

it('finds the shared story destination while retaining the self-host Journey workspace', async () => {
  await selectPlayer()
  fireEvent.change(screen.getByRole('searchbox', { name: 'Find a player tool' }), { target: { value: 'lost harvest' } })
  fireEvent.click(within(screen.getByRole('region', { name: 'Player tool search results' })).getByRole('button', { name: /^Journey/ }))
  expect(within(screen.getByRole('navigation', { name: 'Character sections' })).getByRole('button', { name: 'Progression', exact: true })).toHaveAttribute('aria-pressed', 'true')
  expect(within(screen.getByRole('navigation', { name: 'Progression views' })).getByRole('button', { name: 'Journey', exact: true })).toHaveAttribute('aria-pressed', 'true')
  expect(giveSolari).not.toHaveBeenCalled()
  expect(unlockTestingStations).not.toHaveBeenCalled()
})
function submit(name: string) {
  fireEvent.click(within(screen.getByRole('region', {name: 'Player tools'})).getAllByRole('button', {name, exact: true}).find(button => !button.hasAttribute('aria-expanded'))!)
}
describe('Player workspace', () => {
  it('creates and edits a package with an empty directory and offers it for delivery when a character is selected', async () => {
    window.history.replaceState(null, '', window.location.pathname)
    let packages: ItemPackage[] = []
    vi.mocked(getPlayers).mockResolvedValueOnce({ source: 'live', players: [] })
    vi.mocked(getItemCatalog).mockResolvedValue([])
    vi.mocked(getItemPackages).mockImplementation(async () => packages)
    vi.mocked(saveItemPackage).mockImplementation(async draft => {
      const saved = { ...draft, id: draft.id ?? 'starter' }
      packages = [saved]
      return saved
    })

    render(<PlayersTab />)
    await screen.findByText('No players match.')
    fireEvent.click(screen.getByRole('button', { name: /^Item packages/ }))
    fireEvent.click(await screen.findByRole('button', { name: 'New', exact: true }))
    fireEvent.change(screen.getByRole('textbox', { name: 'Package name' }), { target: { value: 'Starter kit' } })
    fireEvent.change(screen.getByPlaceholderText('type to search by name or template id'), { target: { value: 'Combat_Test' } })
    fireEvent.click(screen.getByRole('button', { name: 'Save package' }))
    await screen.findByRole('option', { name: 'Starter kit (1)' })
    expect(screen.queryByRole('button', { name: /^Give to/ })).not.toBeInTheDocument()

    fireEvent.click(screen.getByRole('button', { name: 'Edit' }))
    fireEvent.change(screen.getByRole('textbox', { name: 'Package name' }), { target: { value: 'Updated kit' } })
    fireEvent.click(screen.getByRole('button', { name: 'Save package' }))
    await screen.findByRole('option', { name: 'Updated kit (1)' })
    expect(saveItemPackage).toHaveBeenLastCalledWith({
      id: 'starter', name: 'Updated kit', items: [{ template: 'Combat_Test', qty: 1, quality: 0 }],
    })
    expect(giveItems).not.toHaveBeenCalled()

    fireEvent.click(screen.getByRole('button', { name: 'Refresh', exact: true }))
    fireEvent.click(await screen.findByRole('button', { name: 'Inspect Aster (41)' }))
    await findTool('give package', /^Give Package/)
    await screen.findByRole('option', { name: 'Updated kit (1)' })
    expect(screen.getByRole('button', { name: 'Give to Aster' })).toBeEnabled()
  })

  it('explains that maxing attributes requires a crafted augment in the character inventory', async () => {
    await selectPlayer()
    const tools = await findTool('max augment', /^Max Augment Attributes/)
    expect(within(tools).getByText(/learn it and craft the augment first/)).toBeVisible()
  })

  it('keeps blueprint import available from the selected player', async () => {
    await selectPlayer()
    fireEvent.click(screen.getByRole('button', { name: 'Items', exact: true }))
    fireEvent.click(screen.getByRole('button', { name: 'Blueprints', exact: true }))
    expect(screen.queryByRole('link', { name: 'Open Base Builder' })).not.toBeInTheDocument()
    expect(screen.getByRole('region', { name: 'Import blueprint' })).toBeInTheDocument()
  })

  it('uses the displayed roster for faction and map totals even when the old summary disagrees', async () => {
    window.history.replaceState(null, '', window.location.pathname)
    vi.mocked(getPlayers).mockResolvedValue({
      source: 'live',
      players: [...players, { ...players[0], id: 43, account_id: 53, controller_id: 63, name: 'GM', faction_id: 0, faction_name: '', map: '' }],
    })
    vi.mocked(getPlayerSummary).mockResolvedValue({
      source: 'live', totals: { players: 17, online: 1, factions: 2 },
      by_faction: [{ name: 'Obsolete faction', count: 17 }], by_map: [{ name: 'Obsolete map', count: 17 }],
    })
    render(<PlayersTab />)
    await screen.findByRole('button', { name: 'Inspect GM (43)' })
    const factionTotal = () => screen.getByRole('heading', { name: 'By faction' }).parentElement
    const mapTotal = () => screen.getByRole('heading', { name: 'By map' }).parentElement
    expect(factionTotal()).toHaveTextContent('3')
    expect(mapTotal()).toHaveTextContent('3')
    expect(within(factionTotal()!.parentElement!).getByText('Unaligned', { exact: true })).toBeInTheDocument()
    expect(within(mapTotal()!.parentElement!).getByText('(none)', { exact: true })).toBeInTheDocument()
    expect(screen.queryByText('Obsolete faction')).not.toBeInTheDocument()
    expect(getPlayerSummary).not.toHaveBeenCalled()

    fireEvent.click(screen.getByRole('button', { name: 'Hide GM' }))
    expect(factionTotal()).toHaveTextContent('2')
    expect(mapTotal()).toHaveTextContent('2')
    expect(screen.queryByRole('button', { name: 'Inspect GM (43)' })).not.toBeInTheDocument()
  })

  it('expands item tools in place and retains sibling cards and item tabs',async()=>{
    await selectPlayer()
    fireEvent.click(screen.getByRole('button',{name:'Items',exact:true}))
    fireEvent.click(screen.getByRole('button',{name:'Appearance',exact:true}))
    const card=screen.getByRole('button',{name:/Grant All Character Swatches/})
    expect(card).toHaveAttribute('aria-expanded','false')
    fireEvent.click(card)
    expect(card).toHaveAttribute('aria-expanded','true')
    expect(screen.getByRole('button',{name:/All Armor Skins/})).toBeInTheDocument()
    expect(screen.getByRole('button',{name:'Appearance',exact:true})).toBeInTheDocument()
    expect(screen.queryByRole('button',{name:/Back to items/i})).not.toBeInTheDocument()
  })
  it('keeps the workspace and current category when selecting another character without reloading the roster', async () => {
    await selectPlayer()
    const workspace=screen.getByRole('region',{name:'Player management'})
    fireEvent.click(screen.getByRole('button',{name:'Items',exact:true}))
    fireEvent.click(screen.getByRole('button',{name:'Appearance',exact:true}))
    const reads=vi.mocked(getPlayers).mock.calls.length
    fireEvent.click(screen.getByRole('button',{name:'Inspect Beryl (42)'}))
    expect(screen.getByRole('region',{name:'Player management'})).toBe(workspace)
    expect(screen.getByRole('button',{name:'Items',exact:true})).toHaveAttribute('aria-pressed','true')
    expect(screen.getByRole('button',{name:'Appearance',exact:true})).toHaveAttribute('aria-pressed','true')
    expect(getPlayers).toHaveBeenCalledTimes(reads)
    expect(new URLSearchParams(window.location.search).get('player_id')).toBe('42')
  })
  it('does not show an old character action result after switching characters', async () => {
    let finish!: (value:{ok:boolean;message:string})=>void
    vi.mocked(giveSolari).mockReturnValue(new Promise(resolve=>{finish=resolve}))
    await selectPlayer(); await findTool('money',/Give Solari/)
    fireEvent.change(screen.getByRole('spinbutton',{name:'Amount'}),{target:{value:'2'}})
    submit('Give Solari')
    fireEvent.click(screen.getByRole('button',{name:'Inspect Beryl (42)'}))
    await act(async()=>finish({ok:true,message:'Old character result'}))
    expect(screen.queryByText('Old character result')).not.toBeInTheDocument()
    expect(screen.queryByRole('spinbutton',{name:'Amount'})).not.toBeInTheDocument()
  })
  it('opens Character Inventory first and places Bank last in Items', async () => {
    await selectPlayer()
    fireEvent.click(screen.getByRole('button',{name:'Items',exact:true}))
    const tabs=within(screen.getByRole('navigation',{name:'Items views'})).getAllByRole('button')
    expect(tabs[0]).toHaveTextContent('Character Inventory')
    expect(tabs[0]).toHaveAttribute('aria-pressed','true')
    expect(tabs.at(-1)).toHaveTextContent('Bank')
    expect(screen.queryByRole('button',{name:'Backpack & bank',exact:true})).not.toBeInTheDocument()
    expect(screen.queryByRole('button',{name:'Item tools & recovery',exact:true})).not.toBeInTheDocument()
  })
  it('shows Scrip separately and opens its adjustment tool', async () => {
    await selectPlayer()
    const label = screen.getByText('Scrip', {exact: true})
    expect(label.parentElement).toHaveTextContent('50')
    fireEvent.click(within(label.parentElement!).getByRole('button', {name:'Adjust'}))
    expect(await screen.findByText('Current Scrip')).toBeInTheDocument()
    expect(screen.getByRole('spinbutton', {name:'Amount'})).toBeInTheDocument()
  })
  it('retains every existing action in the searchable catalog and all-tools view', async () => {
    const tools=getPlayerActionTools(false)
    expect(tools).toHaveLength(57)
    expect(new Set(tools.map(tool=>tool.id)).size).toBe(57)
    expect(tools).toContainEqual(expect.objectContaining({id:'grant-emotes',label:'Emotes'}))
    expect(tools).toContainEqual(expect.objectContaining({id:'max-augmentation-schematics',label:'Grant All Augmentation Schematics — Max Level'}))
    expect(tools.every(tool=>['Overview','Items','Progression','Activity','Advanced'].includes(playerToolHome(tool.group,tool.id)))).toBe(true)
    await selectPlayer()
    fireEvent.click(screen.getByRole('button',{name:'Advanced',exact:true}))
    fireEvent.click(screen.getByRole('button',{name:'All tools',exact:true}))
    const management=screen.getByRole('region',{name:'Player management'})
    for(const tool of tools) expect(within(management).getByText(tool.label,{exact:true})).toBeInTheDocument()
    expect(management.querySelectorAll('.player-tool-choice')).toHaveLength(tools.length)
  })

  it('keeps directory selection and filters with the dedicated Teleport Locations tab in either app experience', async () => {
    localStorage.setItem(COMMAND_DECK_KEY, '0')
    await selectPlayer()
    expect(within(screen.getByRole('navigation', {name: 'Character sections'})).getAllByRole('button')).toHaveLength(6)
    expect(within(screen.getByRole('navigation', {name: 'Character sections'})).getByRole('button', {name: 'Teleport Locations'})).toBeTruthy()
    fireEvent.change(screen.getByRole('searchbox', {name: 'Search players'}), {target: {value: 'DeepDesert'}})
    expect(screen.queryByRole('button', {name: 'Inspect Aster (41)'})).not.toBeInTheDocument()
    expect(screen.getByRole('heading', {name: 'Aster', exact: true})).toBeInTheDocument()
    expect(screen.getByText(/outside the current directory filter/)).toBeInTheDocument()
    fireEvent.click(screen.getByRole('button', {name: 'Items', exact: true}))
    expect(screen.getByRole('button', {name: 'Inspect Beryl (42)'})).toBeInTheDocument()
  })
  it('searches across task homes and preserves the open draft while searching', async () => {
    await selectPlayer()
    await findTool('money', /Give Solari/)
    fireEvent.change(screen.getByRole('spinbutton', {name: 'Amount'}), {target: {value: '123'}})
    fireEvent.change(screen.getByRole('searchbox', {name: 'Find a player tool'}), {target: {value: 'zzzz-no-such-tool'}})
    expect(screen.getByText('No matching tools.')).toBeInTheDocument()
    fireEvent.change(screen.getByRole('searchbox', {name: 'Find a player tool'}), {target: {value: ''}})
    expect(screen.getByRole('spinbutton', {name: 'Amount'})).toHaveValue(123)
    expect(giveSolari).not.toHaveBeenCalled()
    submit('Give Solari')
    await waitFor(() => expect(giveSolari).toHaveBeenCalledExactlyOnceWith(61,123))
  })
  it('shows pending and completion feedback beside the current task', async () => {
    let finish!: (value: {ok: boolean;message: string}) => void
    vi.mocked(giveSolari).mockReturnValue(new Promise(resolve => { finish=resolve }))
    await selectPlayer(); await findTool('money', /Give Solari/)
    fireEvent.change(screen.getByRole('spinbutton', {name: 'Amount'}), {target: {value: '2'}})
    submit('Give Solari')
    expect(screen.getByText('Give Solari…')).toBeInTheDocument()
    vi.useFakeTimers()
    await act(async () => finish({ok:true,message:'Solari granted.\nVerified.'}))
    expect(screen.getByText(/Solari granted/)).toBeInTheDocument()
    expect(screen.getByRole('button',{name:'Dismiss action result'})).toBeInTheDocument()
    act(() => vi.advanceTimersByTime(5000))
    expect(screen.queryByText(/Solari granted/)).not.toBeInTheDocument()
  })
  it('keeps failed action feedback until dismissed', async () => {
    let fail!: (reason: Error) => void
    vi.mocked(giveSolari).mockReturnValue(new Promise((_resolve,reject) => {fail=reject}))
    await selectPlayer(); await findTool('money', /Give Solari/)
    fireEvent.change(screen.getByRole('spinbutton', {name:'Amount'}), {target:{value:'2'}})
    submit('Give Solari')
    vi.useFakeTimers()
    await act(async () => fail(new Error('Unable to adjust currency.')))
    act(() => vi.advanceTimersByTime(10000))
    expect(screen.getByText('Unable to adjust currency.')).toBeInTheDocument()
    fireEvent.click(screen.getByRole('button',{name:'Dismiss action result'}))
    expect(screen.queryByText('Unable to adjust currency.')).not.toBeInTheDocument()
  })
  it('does not carry mutation input into another player', async () => {
    await selectPlayer(); await findTool('money', /Give Solari/)
    fireEvent.change(screen.getByRole('spinbutton', {name: 'Amount'}), {target: {value: '123'}})
    fireEvent.click(screen.getByRole('button', {name: 'Inspect Beryl (42)'}))
    expect(screen.queryByRole('spinbutton', {name: 'Amount'})).not.toBeInTheDocument()
    await findTool('money', /Give Solari/)
    expect(screen.getByRole('spinbutton', {name: 'Amount'})).toHaveValue(null)
    expect(giveSolari).not.toHaveBeenCalled()
  })
  it('preserves Testing Station choices, selected player and confirmation', async () => {
    vi.spyOn(window,'confirm').mockReturnValue(true)
    vi.mocked(unlockTestingStations).mockResolvedValue({ok:true,message:'Unlocked.'})
    await selectPlayer(); await findTool('Dungeon Unlock Overrides', /Dungeon Unlock Overrides/)
    const station=screen.getByRole('combobox',{name:'Dungeon'})
    expect(within(station).getAllByRole('option')).toHaveLength(8)
    fireEvent.change(station,{target:{value:'DA_Dgn_136_Fire'}})
    expect(screen.queryByRole('spinbutton',{name:'Challenge level to unlock'})).not.toBeInTheDocument()
    submit('Dungeon Unlock Overrides')
    await waitFor(()=>expect(unlockTestingStations).toHaveBeenCalledExactlyOnceWith(41,61,51,'DA_Dgn_136_Fire'))
    expect(window.confirm).toHaveBeenCalledWith(expect.stringContaining('Aster'))
  })
  it('retains both destructive confirmations and makes cancelled deletion inert', async () => {
    vi.spyOn(window,'confirm').mockReturnValue(false)
    vi.spyOn(window,'prompt').mockReturnValue('')
    await selectPlayer(); await findTool('Delete Account', /Delete Account/)
    submit('Delete Account (permanent)')
    expect(window.confirm).toHaveBeenCalled()
    expect(window.prompt).not.toHaveBeenCalled()
    expect(deleteAccount).not.toHaveBeenCalled()
  })
  it('prevents mutations after a failed roster refresh', async () => {
    await selectPlayer(); await findTool('money', /Give Solari/)
    vi.mocked(getPlayers).mockRejectedValueOnce(new Error('Connection unavailable'))
    fireEvent.click(screen.getByRole('button',{name:'Refresh',exact:true}))
    expect(await screen.findByRole('alert')).toHaveTextContent('Connection unavailable')
    expect(screen.getByText(/Editing is available when the live game database is connected/)).toBeInTheDocument()
    expect(screen.queryByRole('spinbutton',{name:'Amount'})).not.toBeInTheDocument()
  })
  it('honors an existing storage deep link and lets the user leave that scope', async () => {
    window.history.replaceState(null,'','/players')
    await selectPlayer()
    act(()=>{window.history.pushState(null,'','/players?player_id=42&section=inventory&scope_type=storage&scope_id=50001&location_type=storage&location_id=50001');window.dispatchEvent(new PopStateEvent('popstate'))})
    await waitFor(()=>expect(screen.getByRole('button',{name:'Storage containers',exact:true})).toHaveAttribute('aria-pressed','true'))
    expect(screen.getByRole('heading',{name:'Beryl',exact:true})).toBeInTheDocument()
    fireEvent.click(screen.getByRole('button',{name:'Character Inventory',exact:true}))
    expect(window.location.search).not.toContain('scope_type')
    expect(screen.getByRole('button',{name:'Character Inventory',exact:true})).toHaveAttribute('aria-pressed','true')
    window.history.replaceState(null,'','/players')
  })
})

it('keeps contracts separate and routes skill search to the combined trainers card without bypassing confirmation', async () => {
  vi.mocked(getTrainerCatalog).mockResolvedValue({ok:true,source:'live',total:1,trainers:[{job:'Mentat',name:'Mentat',contract_count:1,skill_count:1}]})
  vi.mocked(getTrainerStatus).mockResolvedValue({ok:true,source:'live',account_id:51,has_pawn:true,jobs:[],total:1})
  vi.spyOn(window,'confirm').mockReturnValue(false)
  await selectPlayer()
  await findTool('Enable All Skills', /Trainers and Skills/)
  expect(screen.getByRole('button',{name:/Trainers and Skills/})).toHaveAttribute('aria-expanded','true')
  expect(screen.getByRole('button',{name:/Complete Contracts/})).toHaveAttribute('aria-expanded','false')
  const contracts=screen.getByRole('button',{name:/Complete Contracts/})
  const trainers=screen.getByRole('button',{name:/Trainers and Skills/})
  const codex=screen.getByRole('button',{name:/Complete Codex/})
  expect(contracts.compareDocumentPosition(trainers) & Node.DOCUMENT_POSITION_FOLLOWING).toBeTruthy()
  expect(trainers.compareDocumentPosition(codex) & Node.DOCUMENT_POSITION_FOLLOWING).toBeTruthy()
  await screen.findByText('Mentat',{selector:'span.flex-1'})
  fireEvent.click(screen.getByRole('button',{name:'Enable all skills',exact:true}))
  expect(window.confirm).toHaveBeenCalledOnce()
  expect(grantAllSkills).not.toHaveBeenCalled()
  expect(window.confirm).toHaveBeenCalledWith(expect.stringContaining('20 spendable skill points'))
  expect(window.confirm).toHaveBeenCalledWith(expect.stringContaining('Intel to 100'))
  expect(window.confirm).not.toHaveBeenCalledWith(expect.stringContaining('AFTER'))
})

it('distinguishes Part 1 from the two War Profiteer endings', async () => {
  const contracts = ['07_Ambrose_P1', '08_Ambrose_P2_DidNotUsePoison', '09_Ambrose_P2_UsedPoison']
    .map(stage => ({ id: 'DA_CT_Fac_Atre_Rank03_' + stage, name: 'The War Profiteer' }))
  vi.mocked(getContracts).mockResolvedValue({ ok: true, total: 3, contracts })
  vi.mocked(completeContract).mockResolvedValue({ ok: true, message: 'Completed.' })
  vi.spyOn(window, 'confirm').mockReturnValue(true)
  await selectPlayer()
  await findTool('Complete Contracts', /Complete Contracts/)
  const list = await screen.findByRole('listbox', { name: 'Contract' })
  await waitFor(() => expect(list).toHaveValue(contracts[0].id))
  expect(within(list).getByRole('option', { name: /Part 1 only/ })).toHaveValue(contracts[0].id)
  expect(within(list).getByRole('option', { name: /Finish using poison/ })).toHaveValue(contracts[2].id)
  fireEvent.change(list, { target: { value: contracts[1].id } })
  expect(list).toHaveValue(contracts[1].id)
  submit('Complete Contract')
  await waitFor(() => expect(completeContract).toHaveBeenCalledExactlyOnceWith(51, contracts[1].id))
})

it('offers journal cleanup separately from completion only for the spared ending', async () => {
  const contracts = ['07_Ambrose_P1', '08_Ambrose_P2_DidNotUsePoison', '09_Ambrose_P2_UsedPoison']
    .map(stage => ({ id: 'DA_CT_Fac_Atre_Rank03_' + stage, name: 'The War Profiteer' }))
  vi.mocked(getContracts).mockResolvedValue({ ok: true, total: 3, contracts })
  vi.mocked(applyProgressionPreset).mockResolvedValue({ ok: true, message: 'History updated.' })
  await selectPlayer()
  await findTool('Complete Contracts', /Complete Contracts/)
  const list = await screen.findByRole('listbox', { name: 'Contract' })
  fireEvent.change(list, { target: { value: contracts[2].id } })
  expect(screen.queryByRole('button', { name: 'Clear stuck card' })).toBeNull()
  fireEvent.change(list, { target: { value: contracts[1].id } })
  expect(screen.getByText(/six entries from contract history/)).toBeTruthy()
  fireEvent.click(screen.getByRole('button', { name: 'Clear stuck card' }))
  await waitFor(() => expect(applyProgressionPreset).toHaveBeenCalledExactlyOnceWith(51, 'faction_atreides_complete', true, 'clear-journal'))
  expect(completeContract).not.toHaveBeenCalled()
})

it('finds contracts by game name and completes the selected internal ID', async () => {
  const id = 'DA_CT_Survival1_DynEnc_AssassinJabalE_01'
  vi.mocked(getContracts).mockResolvedValue({ ok: true, total: 4, contracts: [
    { id, name: 'Darkwood Depot Target', alias: 'Survival1_DynEnc_AssassinJabalE_01' },
    { id: 'DA_CT_Fac_Atre_Rank00_02_SpyReport', name: 'The Missing Spy' },
    { id: 'DA_CT_Fac_Hark_Rank00_02_SpyReport', name: 'The Missing Spy' },
    { id: 'DA_CT_Survival1_SandFlies1_01', name: 'Scout the Enemy', chains: ['Counter-Insurgency'] },
  ] })
  vi.mocked(completeContract).mockResolvedValue({ ok: true, message: 'Completed.' })
  vi.spyOn(window, 'confirm').mockReturnValue(true)
  await selectPlayer()
  await findTool('Complete Contracts', /Complete Contracts/)
  const picker = await screen.findByRole('listbox', { name: 'Contract' })
  expect(within(picker).getAllByRole('option', { name: /The Missing Spy — DA_CT_/ })).toHaveLength(2)
  const search = screen.getByRole('textbox', { name: 'Search contracts' })
  fireEvent.change(search, { target: { value: 'counter' } })
  expect(within(picker).getAllByRole('option')).toHaveLength(1)
  expect(within(picker).getByRole('option', { name: 'Scout the Enemy — Counter-Insurgency' })).toHaveValue('DA_CT_Survival1_SandFlies1_01')
  for (const query of ['darkwood', 'AssassinJabalE_01']) {
    fireEvent.change(search, { target: { value: query } })
    expect(within(picker).getAllByRole('option')).toHaveLength(1)
    expect(within(picker).getByRole('option', { name: 'Darkwood Depot Target' })).toHaveValue(id)
  }
  submit('Complete Contract')
  await waitFor(() => expect(completeContract).toHaveBeenCalledExactlyOnceWith(51, id))
})

it('offers one skill-search destination and runs the original skill grant with no trainer prerequisite', async () => {
  vi.mocked(getTrainerCatalog).mockResolvedValue({ok:true,source:'live',total:1,trainers:[{job:'Mentat',name:'Mentat',contract_count:1,skill_count:1}]})
  vi.mocked(getTrainerStatus).mockResolvedValue({ok:true,source:'live',account_id:51,has_pawn:true,jobs:[],total:1})
  vi.mocked(grantAllSkills).mockResolvedValue({ok:true,message:'Original skill grant applied.'})
  vi.spyOn(window,'confirm').mockReturnValue(true)
  expect(getPlayerActionTools(false).some(tool=>tool.id==='grant-all-skills')).toBe(false)
  await selectPlayer()
  await findTool('Enable All Skills', /Trainers and Skills/)
  expect(screen.getByText(/20 spendable skill points and at least 100 Intel/)).toBeVisible()
  await screen.findByText('Mentat',{selector:'span.flex-1'})
  fireEvent.click(screen.getByRole('button',{name:'Enable all skills',exact:true}))
  await waitFor(()=>expect(grantAllSkills).toHaveBeenCalledExactlyOnceWith(51))
  expect(window.confirm).toHaveBeenCalledOnce()
  expect(window.confirm).toHaveBeenCalledWith(expect.stringContaining('20 spendable skill points'))
  expect(window.confirm).not.toHaveBeenCalledWith(expect.stringContaining('Unlock Trainers'))
})
