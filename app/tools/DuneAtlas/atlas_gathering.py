"""Resource categories and fair selected-first refresh scheduling."""
import time, threading
def classify(name):
 pickup='_Pickup' in name
 if pickup or any(plant in name for plant in ('BurroBush','SietchStone')):return None
 for family,ore in [('Stravidium','StravidiumOre'),('Titanium','TitaniumOre'),('Azurite','AzuriteOre'),('Bauxite','BauxiteOre'),('Basalt','BasaltOre'),('Rhyolite','RhyoliteOre'),('Magnetite','MagnetiteOre'),('Dolomite','DolomiteRock'),('Erythrite','ErythriteOre')]:
  if family in name:return ore
 if 'GlacialIce' in name:return 'GlacialIce'
 if 'ScrapMetal' in name or 'ScrapElectronics' in name:return 'ScrapMetalWreckage'
 if 'ImpureFuel' in name:return 'FuelCellWreckage'
 if 'Jasmium' in name:return 'JasmiumOre'
 if 'Saguaro' in name:return 'SaguaroPlant'
 if 'Primrose' in name:return 'PrimroseField'
 if 'Cistanche' in name:return 'CistanchePlant'
 return None

POLAR='PolarCap_1'
POLAR_KINDS=('GlacialIce', 'TitaniumOre', 'StravidiumOre', 'AzuriteOre', 'BauxiteOre', 'BasaltOre', 'RhyoliteOre', 'MagnetiteOre', 'DolomiteRock', 'ErythriteOre', 'JasmiumOre')
KINDS=('TitaniumOre', 'StravidiumOre', 'AzuriteOre', 'BauxiteOre', 'BasaltOre', 'RhyoliteOre', 'MagnetiteOre', 'DolomiteRock', 'ErythriteOre', 'JasmiumOre', 'SaguaroPlant', 'PrimroseField', 'CistanchePlant', 'ScrapMetalWreckage', 'FuelCellWreckage')
class Queue:
    def __init__(self,preferences=None,clock=time.monotonic):
        self.clock=clock;self.lock=threading.RLock();self.selected=set();self.finished={};self.retry={};self.sequence={};self.serial=0;self.region='DeepDesert';self.update(preferences or {})
    def update(self,preferences):
        self.update_many([preferences])
    def update_many(self,preferences):
        with self.lock:
            self.region=min((p.get('region','DeepDesert') for p in preferences),default='DeepDesert')
            self.selected={(p.get('region','DeepDesert'),v.split(':')[-1]) for p in preferences for v in p.get('layers',[]) if v.startswith('poi:resource:') and v.split(':')[-1] in (POLAR_KINDS if p.get('region')==POLAR else KINDS)}
            for key in sorted(self.selected):
                if key not in self.sequence:self.sequence[key]=self.serial;self.serial+=1
    def next(self, *, selected_only=False, excluded_regions=()):
        with self.lock:
            if selected_only and not self.selected:return None
            now=self.clock();candidates=[]
            for region in ('DeepDesert','HaggaBasin',POLAR):
                if region in excluded_regions:continue
                if region==POLAR and self.region!=POLAR and not any(key[0]==POLAR for key in self.selected):continue
                kinds=POLAR_KINDS if region==POLAR else KINDS
                for kind in kinds:
                    key=(region,kind)
                    if selected_only and key not in self.selected:continue
                    if now<self.retry.get(key,0) or key in self.finished and now-self.finished[key]<900:continue
                    # Newly selected, unscanned categories are P0. Selected
                    # refreshes follow; hidden categories rotate behind them.
                    priority=0 if key in self.selected and key not in self.finished else 1 if key in self.selected else 2
                    candidates.append(((priority,self.finished.get(key,-1),0 if region==self.region else 1,self.sequence.get(key,1000),kinds.index(kind)),key))
            return min(candidates)[1] if candidates else None
    def reset_world(self,region):
        with self.lock:
            self.finished={k:v for k,v in self.finished.items() if k[0]!=region}
            self.retry={k:v for k,v in self.retry.items() if k[0]!=region}
    def finish(self,key,success=True):
        with self.lock:
            if success:self.finished[key]=self.clock();self.retry.pop(key,None)
            else:self.retry[key]=self.clock()+300
