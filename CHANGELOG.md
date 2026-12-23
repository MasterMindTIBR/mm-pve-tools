# Changelog

Todas as mudanças notáveis deste projeto ficam aqui. Formato baseado em
[Keep a Changelog](https://keepachangelog.com/pt-BR/1.1.0/); versão segue
[SemVer](https://semver.org/lang/pt-BR/).

## [Unreleased]

## [0.3.5] - 2026-12-23

### Alterado

- O apply segura a trava do dpkg (`lock-frontend`) enquanto trabalha, para um
  upgrade não começar no meio dele. Sem mudança a fazer isso dura menos de um
  segundo; um `apt-get` manual que caia nesse instante avisa que a trava é do
  mm-pve, e basta repetir ou usar `-o DPkg::Lock::Timeout=60`.
- Só um apply por vez em cada node: timer, GUI e CLI esperam uns pelos outros.

### Corrigido

- O apply do timer não roda mais no meio de um upgrade: com apt/dpkg em
  andamento ele sai com sucesso, sem mudar nada, e tenta no ciclo seguinte. A
  verificação já existia, mas testava a trava com `flock()`, que não enxerga a
  trava `fcntl()` do apt/dpkg, e por isso nunca detectava o upgrade. O reload
  dos daemons podia coincidir com o do próprio pacote do PVE e deixar o
  `pve-ha-lrm` parado. O `dpkg_locked` da aba Updates tinha o mesmo erro.
- O reload agendado pelo apply da GUI também respeita o apt/dpkg: fica
  pendente e o próximo apply o executa.
- Daemon que não volta depois do reload não bloqueia mais o módulo até um
  `mm-pve patch clear-failures` manual. O patch continua sendo revertido e o
  status mostra a falha com o horário da próxima tentativa, que é automática:
  no ciclo seguinte e depois com espera crescente, até 6 horas. Falha de
  âncora ou de compilação continua esperando mudança de versão.

## [0.3.4] - 2026-11-24

### Alterado

- Branding: a pré-visualização mostra o logo no tamanho real do cabeçalho do
  PVE (200×35 px), sobre o fundo do tema claro e do escuro, junto do texto do
  topo, e diz quantos pixels o logo vai ocupar. Logo com proporção menor que
  3:1 (empilhado, como nuvem em cima e nome embaixo) gera um aviso de que vai
  ficar pequeno, e o campo do logo orienta usar a versão horizontal, sem
  slogan, com fundo transparente (cerca de 400×70 px).

### Corrigido

- Diagnóstico: a aba mostra sempre uma linha por node do cluster, inclusive
  os offline, com "-" onde ainda não há dado. Recarregar não esvazia mais a
  grade: cada linha mostra que está carregando e é atualizada no lugar, e o
  botão fica travado até todos os nodes responderem. Antes, dois cliques
  seguidos duplicavam os nodes e não havia sinal de carregamento.

## [0.3.3] - 2026-11-24

Correções vindas da primeira instalação em produção (cluster de 6 nodes com
versões diferentes do PVE 9). Provada no cluster do lab
(`docs/lab-evidence/2026-11-24.md`).

### Adicionado

- A tela do MM Tools segue o idioma escolhido no PVE: inglês, português do
  Brasil e espanhol, com inglês como padrão para os outros idiomas. A aba
  Sobre também é traduzida.
- **Ligar todos** e **Desligar todos** na aba General, com uma confirmação
  que lista o que muda em cada módulo. A General mostra em quantos nodes cada
  módulo está aplicado e destaca os nodes com falha.
- Updates: painel "Atualização em andamento" com modo, nodes, node atual,
  fase (apt update, upgrade, triggers, apply) e tempo decorrido; estado por
  node na grade; cancelamento do bulk, que tira da fila os nodes ainda não
  iniciados.

### Alterado

- Ligar e desligar módulo só na aba General. Sai o botão **Apply on all
  nodes**. As outras abas mostram uma faixa quando o módulo está desligado e
  continuam deixando preparar a configuração, como o logo do branding.
- Logs, Task Log, estado dos jobs, saída do CLI e erros da API ficam sempre
  em inglês, inclusive as recusas de limite de pool.
- Updates: um bulk por vez no cluster; um segundo pedido é recusado e
  informa o que já está rodando. Upgrade bem-sucedido com apply falho vira
  aviso, sem parar a fila.
- O status dos patches é honesto: `error` ou `partial` quando o último
  apply falhou, `outdated` quando o arquivo tem uma chamada de outra versão.
  A falha anterior é limpa sozinha quando o pacote dono muda de versão.

### Corrigido

- Patches dos módulos valem em todas as versões do PVE 9 em uso, sem depender
  da assinatura de cada versão. O CI confere as âncoras em cinco conjuntos de
  versões.
- Atualizar o pacote não deixa mais a chamada antiga junto da nova. Na
  0.3.2, um node atualizado contava duas vezes o disco novo no limite do pool.
- Texto com acento (nome de VM, pool ou usuário) aparece uma vez só e
  correto no Task Log, nos arquivos de estado e na API.
- Branding: com o módulo desligado, a GUI não gera mais um erro 500 em cada
  carga de página, e a aba avisa que o módulo está desligado em vez de
  salvar calada. O logo do cliente cabe no cabeçalho e não é invertido no
  tema escuro.
- Resize de VM desligada e alocação sem formato não são mais recusados como
  pedido malformado pelo poollimits.
- A limpeza de jobs e bulks antigos do updates não dá mais erro 500.
- A grade de updates não perde o estado de um node quando a resposta chega
  durante a atualização automática da tela, e respostas que chegam depois de
  fechar uma aba não geram mais erro no navegador.

## [0.3.2] - 2026-11-11

### Adicionado

- Aba General do MM Tools com **Ligar** e **Desligar** por módulo: confirma
  o que vai acontecer (no poollimits, o recarregamento dos daemons em todos
  os nodes), grava a lista de módulos conferindo o digest e já aplica em
  todos os nodes. Todos os módulos aparecem sempre, com o que cada um faz.
  Só quem tem `Sys.Modify` em `/` vê os botões habilitados.

## [0.3.1] - 2026-11-10

### Alterado

- O `mm-pve-tools` passa a exigir o `pve-file-restore-ntfs3g` 2.1.11 ou mais
  novo, a versão com a imagem de restore `1.0.0+ntfs3g11`, que é a publicada
  no canal `stable` e a usada na prova do lab. Antes aceitava a 2.0.0.

## [0.3.0] - 2026-11-10

Limites por pool, atualização dos nodes pela GUI, console padrão por tipo e
fim do pop-up de assinatura. Provada num cluster PVE 9.2 de três nodes
(`docs/lab-evidence/2026-11-10.md`). Os três módulos novos vêm desligados.

### Adicionado

- Módulo **poollimits**: limite de vCPU, RAM, disco total e disco por
  storage em cada pool, cada um com seu liga/desliga. O pool conta o que está
  alocado ou só o que está ligado. O limite vale em create, clone, restore,
  entrada no pool, hardware edit, resize, import, alocação no storage, start
  pela CLI, API e HA, e migração; a recusa acontece antes de qualquer efeito
  e diz o pool, o uso atual, o pedido e o limite. Aba "Limites" no painel do
  pool: edita quem tem `Sys.Modify` em `/`; quem tem só `Pool.Audit` vê sem
  editar.
- Módulo **updates**: dashboard de atualização dos nodes no Datacenter. Um
  node, uma seleção ou todos, em sequência ou em paralelo, com o status de
  cada node. Sugere reboot só quando o kernel muda; o reboot pede
  confirmação tripla na GUI, e o backend repete a checagem e exige
  `Sys.PowerMgmt`. O trabalho roda numa unit transitória do systemd, com
  log no Task Log.
- Módulo **ui**: console padrão separado para VM e CT, com padrão do
  cluster e preferência por usuário em "My Settings" (sem preferência, vale
  a do cluster). Opção de esconder só o pop-up de assinatura.

### Alterado

- A tela MasterMind do Datacenter passa a se chamar **MM Tools** e ganha a
  aba "Sobre": versão, módulos, links do código e do APT, créditos e
  licença.
- Os patches agora podem mirar módulos de outros pacotes do PVE
  (`qemu-server`, `pve-container`, `libpve-guest-common-perl`,
  `libpve-storage-perl`, `libpve-access-control`), além do `pve-manager`.
  Cada grupo é aplicado e revertido inteiro; cada arquivo é validado como o
  próprio módulo antes de entrar; um patch que falhou antes não trava o
  apply (`mm-pve patch clear-failures`, também chamado na instalação).
- Depois de um patch, os daemons são recarregados com
  `systemctl try-reload-or-restart` (os do HA não aceitam reload).

### Limites conhecidos

- Ligar ou desligar um módulo leva até ~5 minutos para valer em cada node
  (o apply roda num timer). Para valer na hora, rode `mm-pve apply` em cada
  node.
- O modo paralelo do updates atualiza todos os nodes escolhidos ao mesmo
  tempo; o preflight só exige quórum, HA sem erro e Ceph `HEALTH_OK`. Em
  produção, prefira um node de cada vez. O reboot é o do próprio PVE: os
  guests seguem a política de shutdown do HA e do `pve-guests`, e nada é
  migrado antes.
- Não provados no lab: replicação, import de OVA, migração de CT com troca
  de storage, cluster com Ceph e desempenho com muitos guests por pool.
- `mm-pve updates reboot` sem `--confirm`, ou com o nome errado, recusa mas
  sai com rc 255 em vez de 2.
- Erros do gateway com acento chegam ao Task Log com UTF-8 codificado mais
  de uma vez (vem da 0.2.0).

## [0.2.0] - 2026-11-04

Primeira versão publicada. Provada num cluster PVE 9 de três nodes com PBS e
gateway Debian 13 (`docs/lab-evidence/2026-11-03.md`).

### Adicionado

- Núcleo `mm-pve` (`config`, `apply`, `status`, `patch`): estado desejado do
  cluster em `/etc/pve/mm-tools/config.json` (replicado pelo pmxcfs) e
  aplicação por node no boot, a cada 5 minutos e quando o `pve-manager` é
  atualizado (trigger do dpkg). O patch de `index.html.tpl` e `Nodes.pm` é
  transacional e recarrega o pveproxy/pvedaemon só quando algo muda.
- API `/nodes/{node}/mm-tools/...` com as permissões reais do PVE e tarefas
  no Task Log; GUI com a aba MasterMind no Datacenter.
- Módulo **renumber**: troca o VMID com `move_disk`, sem copiar dados.
  Journal com `--resume` e `--rollback`; trata HA (regras do PVE 9), backup
  jobs, replicação, pools, ACLs e cloud-init. Menu "Trocar ID…" na VM.
- Módulo **restore**: publica uma pasta de um backup PBS para a VM do
  cliente por SMB3 somente leitura, por até 168 horas, através da VM gateway.
  Botão "Publicar pasta…" nos backups e lista de publicações ativas.
- Pacote **mm-gw-restore** para a VM gateway: contrato versionado com o node
  (`contract/gw-restore.v1.schema.json`), Samba e nftables isolando cada VM,
  retomada segura depois de falha ou reboot.
- Módulo **branding**: logo e título em todos os nodes; só PNG de até
  256 KiB, gravado pelo sha256 junto com a configuração.
- Pacotes Debian (`debhelper`) com lintian limpo, release em pre-release
  (canal `testing` do APT) e promoção para `stable` com aprovação no
  environment `production`.

### Limites conhecidos

- O restore de arquivos deduplicados grandes do Windows depende do
  `pve-file-restore-ntfs3g` com o plugin de dedup corrigido.
- Duas sessões de restore na mesma VLAN usam o mesmo IP do gateway, e o
  Windows recusa uma segunda credencial no mesmo servidor (erro 1219).
