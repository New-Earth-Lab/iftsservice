#!/bin/bash
export SUB_CONTROL_URI='aeron:ipc'
export SUB_CONTROL_STREAM=903
export PUB_STATUS_URI='aeron:ipc'
export PUB_STATUS_STREAM=904
export PUB_DATA_URI='aeron:ipc'
export PUB_DATA_STREAM=905

export JULIA_PROJECT=/opt/spiders/iftsservice/
export JULIA_NUM_THREADS=2

julia +1.11 -e "using FTSControllerService; FTSControllerService.main(ARGS)"

# julia +1.10 -e "using DMMixerService; DMMixerService.main(ARGS)" &
# sleep 10
# spidersmsg  --stream 102 --cmd serialno=BAX307
# spidersmsg  --stream 102 --cmd bestflat=/mnt/datadrive/DATA/dm/bestflat.fits