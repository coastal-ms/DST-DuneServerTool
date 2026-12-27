import { LocalAtlasPreview, localAtlasPreviewUrl } from './LocalAtlasPreview'
import { AtlasLiveState } from './AtlasLiveState'

export function MapLiveState({ visible = true }: { visible?: boolean }) {
  return localAtlasPreviewUrl ? <LocalAtlasPreview url={localAtlasPreviewUrl} visible={visible} /> : <AtlasLiveState visible={visible} />
}
