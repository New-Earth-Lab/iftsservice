module FTSControllerService
using Hsm
using Aeron
using RTCBlock
using StaticStrings
using SpidersMessageEncoding

aeron_ctx::AeronContext = AeronContext()
const event_queue::Channel{Symbol} = Channel{Symbol}(10)

include("state-machine.jl")

function main(ARGS=[])
    global aeron_ctx = AeronContext()
    # To read from the serial port, we need to 
    RTCBlock.serve(sm, event_queue, aeron=aeron_ctx) do 
        # This is the "sensor-poll-callback"
        # It is executed once per main pool loop. 
        # if !isnothing(sm.serial_port) # TODO:
        yield()
    end
end

end