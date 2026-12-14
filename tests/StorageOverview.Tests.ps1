BeforeAll {
    . (Join-Path $PSScriptRoot '_TestHelpers.ps1')
    Import-DstLib 'Gameplay.ps1'
    Import-DstLib 'GameplayPlayers.ps1'
    Import-DstLib 'GameplayWorld.ps1'
    Import-DstLib 'Database.ps1'
    $script:duneRowConverter = (Get-Item Function:\ConvertTo-DuneRowMaps).ScriptBlock
    function global:Invoke-DuneSqlQuery { throw 'Test must mock Invoke-DuneSqlQuery.' }
    function global:ConvertTo-DuneRowMaps { param($Result) return @($Result.rows) }
}

AfterAll {
    Remove-Item Function:\global:Invoke-DuneSqlQuery -ErrorAction SilentlyContinue
    Remove-Item Function:\global:ConvertTo-DuneRowMaps -ErrorAction SilentlyContinue
}

Describe 'Storage overview container coverage' -Tag 'Pure' {
    It 'selects placeables by real storage inventory instead of class-name text' {
        $script:DuneStorageListSql | Should -Match 'inv\.inventory_type = 4'
        $script:DuneStorageListSql | Should -Not -Match "building_type ILIKE"
    }

    It 'uses a friendly class name for the developer container' {
        Mock Invoke-DuneSqlQuery {
            return @{
                ok = $true
                rows = @(
                    @{
                        id = 123
                        name = ''
                        class = 'Developer_StorageContainer_Placeable'
                        map = 'Hagga Basin'
                        item_count = 0
                        item_templates = ''
                        owner_name = 'Tester'
                    }
                )
            }
        }

        Mock ConvertTo-DuneRowMaps {
            param($Result)
            return @($Result.rows)
        }

        $result = Get-DuneStorageLive -Ip '1.2.3.4'
        $result.ok | Should -BeTrue
        $result.containers.Count | Should -Be 1
        $result.containers[0].class | Should -Be 'Developer Storage Container'
        $result.containers[0].raw_class | Should -Be 'Developer_StorageContainer_Placeable'
    }

    It 'renames only a proven storage placeable and escapes the label' {
        $script:renameSql = ''
        $script:renameReadOnly = $true
        Mock Invoke-DuneSqlQuery {
            param($Ip, $Sql, $ReadOnly)
            $script:renameSql = $Sql
            $script:renameReadOnly = $ReadOnly
            return @{ ok = $true; rows = @(@{ updated_count = '1' }) }
        }
        Mock ConvertTo-DuneRowMaps {
            param($Result)
            return ,@($Result.rows)
        }

        $result = Invoke-DuneStorageRename -Ip '1.2.3.4' -ContainerId 123 -Name "  Duke's Ore  "

        $result.ok | Should -BeTrue
        $result.name | Should -Be "Duke's Ore"
        $script:renameReadOnly | Should -BeFalse
        $script:renameSql | Should -Match 'FROM dune\.placeables'
        $script:renameSql | Should -Match 'inv\.inventory_type = 4'
        $script:renameSql | Should -Match "Duke''s Ore"
    }

    It 'rejects reserved storage names before querying the database' {
        Mock Invoke-DuneSqlQuery { throw 'Reserved names must fail before a query runs.' }

        (Invoke-DuneStorageRename -Ip '1.2.3.4' -ContainerId 123 -Name '##Internal').ok | Should -BeFalse
        (Invoke-DuneStorageRename -Ip '1.2.3.4' -ContainerId 123 -Name 'None').ok | Should -BeFalse
        Should -Invoke Invoke-DuneSqlQuery -Times 0
    }

    It 'guards partial storage stack changes with the quantity originally loaded' {
        $script:stackSql = ''
        Mock Invoke-DuneSqlQuery {
            param($Sql)
            $script:stackSql = $Sql
            return @{ ok = $true; rows = @(@{ item_id = '42' }) }
        }

        $result = Invoke-DuneStorageSetItemStack -Ip '1.2.3.4' -ItemId 42 -StackSize 6 -ExpectedStackSize 10

        $result.ok | Should -BeTrue
        $script:stackSql | Should -Match 'SET stack_size = 6::bigint'
        $script:stackSql | Should -Match 'AND stack_size = 10::bigint'
    }

    It 'reports a stale storage stack update when no row changed' {
        Mock Invoke-DuneSqlQuery {
            return @{ ok = $true; rows = @() }
        }
        Mock ConvertTo-DuneRowMaps {
            param($Result)
            return ,@($Result.rows)
        }

        $result = Invoke-DuneStorageSetItemStack -Ip '1.2.3.4' -ItemId 42 -StackSize 6 -ExpectedStackSize 10

        $result.ok | Should -BeFalse
        $result.error | Should -Match 'quantity changed'
    }

    It 'recognizes a successful storage deletion even though the game function returns void' {
        Mock Invoke-DuneSqlQuery {
            param($Sql)
            $Sql | Should -Match 'SELECT id::text AS item_id, dune.delete_item\(id\) AS result FROM matched'
            $Sql | Should -Match 'AND stack_size = 10::bigint'
            ConvertFrom-DunePsqlCsv -Output "item_id,result`n42,`n" -MaxRows 1
        }
        Mock ConvertTo-DuneRowMaps {
            param($Result)
            return ,@($Result.rows | ForEach-Object { @{item_id = $_[0]; result = $_[1]} })
        }
        $result = Invoke-DuneStorageDeleteItem -Ip '1.2.3.4' -ItemId 42 -ExpectedStackSize 10
        $result.ok | Should -BeTrue
    }

    It 'reports a stale storage deletion when no row matched' {
        Mock Invoke-DuneSqlQuery {
            return @{ ok = $true; rows = @() }
        }
        Mock ConvertTo-DuneRowMaps {
            param($Result)
            return ,@($Result.rows)
        }

        $result = Invoke-DuneStorageDeleteItem -Ip '1.2.3.4' -ItemId 42 -ExpectedStackSize 10

        $result.ok | Should -BeFalse
        $result.error | Should -Match 'quantity changed'
    }

    It 'guards full player item deletion with the quantity originally loaded' {
        $script:deleteSql = ''
        Mock Invoke-DuneSqlQuery {
            param($Sql)
            $script:deleteSql = $Sql
            return @{ ok = $true; rows = @(@{ status = 'deleted'; changed = '1' }) }
        }

        $result = Invoke-DunePlayerDeleteItem -Ip '1.2.3.4' -ItemId 43 -ExpectedStackSize 4

        $result.ok | Should -BeTrue
        $script:deleteSql | Should -Match 'FROM dune\.items'
        $script:deleteSql | Should -Match 'AND i\.stack_size = 4::bigint'
        $script:deleteSql | Should -Match 'FOR UPDATE'
        $script:deleteSql | Should -Match 'inventory_type = 33'
        $script:deleteSql | Should -Match 'component_name_hash = -689927216'
    }

    It 'blocks every exact Reserve item instead of deleting it' {
        Mock Invoke-DuneSqlQuery {
            return @{ ok = $true; rows = @(@{ status = 'reserve_blocked'; changed = '0' }) }
        }
        $result = Invoke-DunePlayerDeleteItem -Ip '1.2.3.4' -ItemId 43 -ExpectedStackSize 4
        $result.ok | Should -BeFalse
        $result.error | Should -Match 'Reserve items cannot be deleted'
    }

    It 'blocks Reserve quantity reductions while allowing non-destructive increases' {
        Mock ConvertTo-DuneRowMaps { param($Result) & $script:duneRowConverter -Result $Result }
        Mock Invoke-DuneSqlQuery {
            param($Sql)
            if ($Sql -match 'SET stack_size = 3') {
                return @{ ok = $true; columns = @('status'); rows = @(,@('reserve_blocked')) }
            }
            return @{ ok = $true; columns = @('status'); rows = @(,@('updated')) }
        }
        (Invoke-DunePlayerSetItemStack -Ip fixture -ItemId 43 -StackSize 3 -ExpectedStackSize 4).ok | Should -BeFalse
        (Invoke-DunePlayerSetItemStack -Ip fixture -ItemId 43 -StackSize 5 -ExpectedStackSize 4).ok | Should -BeTrue
    }

    Describe 'Placed-base portable blueprint ids' -Tag 'Pure' {
        It 'emits matching one-based placeable and pentashield ids' {
            function global:Invoke-DuneSqlQuery {
                param($Ip, $Sql)
                if ($Sql -match 'FROM dune\.building_instances') {
                    return @{
                        ok = $true
                        rows = @(@{
                            building_type = 'Atreides_Outpost_Foundation'
                            transform = '0,0,0,0,0,0,1'
                            owner_entity_id = 42
                        })
                    }
                }
                return @{
                    ok = $true
                    rows = @(@{
                        building_type = 'Choam_PentashieldSurfaceHorizontal_Placeable'
                        location = '(0,0,256)'
                        rotation = '(0,0,0,1)'
                        properties = '{"Choam_PentashieldSurfaceHorizontal_C":{"m_Scale":[10,20,30]}}'
                    })
                }
            }
            function global:ConvertTo-DuneRowMaps {
                param($Result)
                return @($Result.rows)
            }

            try {
                $result = Get-DuneBaseExportLive -Ip '1.2.3.4' -BaseId 123

                $result.ok | Should -BeTrue
                @($result.blueprint.placeables).Count | Should -Be 1
                @($result.blueprint.pentashields).Count | Should -Be 1
                $result.blueprint.placeables[0].placeable_id | Should -Be 1
                $result.blueprint.pentashields[0].placeable_id | Should -Be 1
            } finally {
                Remove-Item Function:\global:Invoke-DuneSqlQuery -ErrorAction SilentlyContinue
                Remove-Item Function:\global:ConvertTo-DuneRowMaps -ErrorAction SilentlyContinue
            }
        }
    }
}
