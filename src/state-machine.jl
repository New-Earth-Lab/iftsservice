using LinearAlgebra
using LibSerialPort
using StringViews

const DType = Int64

# These are our variables for the service plus a state machine context to keep
# track of our current state.
Base.@kwdef mutable struct FTSHsm <: Hsm.AbstractStateMachine
    # This tracks the state of the block
    context::Hsm.StateMachineContext=Hsm.StateMachineContext()

    ###### These are our set-able variables
    # serial_port_name::String="/dev/ttyACM3"
    serial_no::String="10599630"
    baudrate::Int=115200
    lower_scan_limit_mm::Float64=-4.00
    upper_scan_limit_mm::Float64=4.00
    scan_speed_mm_per_s::Float64=0.360

    # TODO (once adam has right code back on FTS controller)
    # scan_length_mm
    # scan_speed_mm/s

    ## Our working variables / scratch spaces
    serial_port::Union{Nothing,SerialPort}=nothing
    readout_task::Union{Nothing,Task}=nothing

    # Buffer for publishing summed setpoint
    output_buffer::Vector{UInt8}=zeros(UInt8,2112)
    output_channel::Union{Nothing,Aeron.AeronPublication}=nothing

end

function usbname_from_serno(serno::AbstractString)
    for portname in get_port_list()
        sp = SerialPort(portname)
        if LibSerialPort.sp_get_port_usb_serial(sp) == serno
            return portname
        end
    end
    return nothing
end

#==


Input IFTS scan limits in [mm] and speed in [mm/s] as       '<[lower limit],[upper limit],[scan speed]>'.

The [lower limit] must be larger than or equal to -9.000 mm and smaller than the [upper limit]. If the [lower limit] is positive, use the '+' symbol.
The [upper limit] must be smaller than or equal to 9.000 mm and larger than 0.0 mm.
The [upper limit] and [lower limit] must have a minimum difference of 0.100 mm.
The [scan speed] must be between 0.360 mm/s and 1.200 mm/s, and must be positive.

Ensure the number of characters is correct for each input
For example:      <-09.000,09.000,1.200>     or     <+05.000,08.000,0.360>
waiting for input...


==#
using Printf
function prepare_input_command(lower_scan_limit_mm, upper_scan_limit_mm, scan_speed_mm_per_s)
    conn_string =  @sprintf("<%+07.3f,%06.3f,%05.3f>\n", lower_scan_limit_mm, upper_scan_limit_mm, scan_speed_mm_per_s)
    println(replace(conn_string, "\n"=>"\nconn string: "))
    return conn_string
end



# These variables are the externally visible state 
# that will be reported to any listeners when requested.
function RTCBlock.statevariables(sm::FTSHsm)
    state =  (;
        sm.serial_no,
        sm.baudrate,
        sm.lower_scan_limit_mm,
        sm.upper_scan_limit_mm,
        sm.scan_speed_mm_per_s,
    )
    return state
end

const sm = FTSHsm()

include("generic-device-state-machine.jl")


# Hsm.on_entry!(sm, :Waiting) do 
# end

# Receive properties
Hsm.on_event!(sm, :Top, :serial_no) do payload
    event_info = EventMessage(payload, initialize=false)
    display(event_info)
    sm.serial_no = getargument(String, event_info)
    return Hsm.Handled
end
Hsm.on_event!(sm, :Top, :baudrate) do payload
    event_info = EventMessage(payload, initialize=false)
    sm.baudrate = getargument(Float64, event_info)
    return Hsm.Handled
end
Hsm.on_event!(sm, :Top, :lower_scan_limit_mm) do payload
    event_info = EventMessage(payload, initialize=false)
    sm.lower_scan_limit_mm = getargument(Float64, event_info)
    return Hsm.Handled
end
Hsm.on_event!(sm, :Top, :upper_scan_limit_mm) do payload
    event_info = EventMessage(payload, initialize=false)
    sm.upper_scan_limit_mm = getargument(Float64, event_info)
    return Hsm.Handled
end
Hsm.on_event!(sm, :Top, :scan_speed_mm_per_s) do payload
    event_info = EventMessage(payload, initialize=false)
    sm.scan_speed_mm_per_s = getargument(Float64, event_info)
    return Hsm.Handled
end


Hsm.on_event!(sm, :Waiting, :Connect) do payload

    serial_port_name  = usbname_from_serno(sm.serial_no)
    if isnothing(serial_port_name)
        @error "Could not find a serial port with a device matching the requested serial number" sm.serial_no
        Hsm.transition!(sm, :Error)
        return Hsm.Handled
    end

    try
        sm.serial_port = LibSerialPort.open(serial_port_name, sm.baudrate)
    catch err
        @error "Could not connect to serial port" exception=(err,catch_backtrace())
        Hsm.transition!(sm, :Error)
        return Hsm.Handled
    end
    @info "Connected to serial port"
    try
        ## Read some contents from the serial port.
        # Check that either we are already getting data (we are reconnecting
        # after previously configuring) or we are seeing the initial user-input
        # prompt.
        # If we are the initial prompt (and it was printed before we connected)
        # we can re-trigger it by sending *new-line*. We therefore just always
        # send a new-line upon connection.
        charbuf = Vector{UInt8}()
        sizehint!(charbuf, 512)
        @info "Detecting banner or data stream"
        # write(sm.serial_port,'\n')
        write(sm.serial_port,".\n") # need to send some garbage to trigger the banner if it's just started up
        while !contains(StringView(charbuf),r"(\d{8}|Invalid starting marker.+|waiting for input...)(\r|\n|\r\|\r\n)")
            println("read...")
            push!(charbuf, read(sm.serial_port, UInt8))
            println("waiting for starting marker -- got: >>", StringView(charbuf), "<<")
        end

        if contains(StringView(charbuf),r"(\d{8})")
            @info "Found datastream" msg=StringView(charbuf)
            empty!(charbuf)
        else
            @info "Found banner" msg=StringView(charbuf)
            empty!(charbuf)
            i = 0
            while true
                i += 1
                if length(charbuf) > 4 && StringView(@view(charbuf[end-4:end])) != "...\r\n"
                    # We are at user input-prompt
                    cmd = prepare_input_command(
                        sm.lower_scan_limit_mm,
                        sm.upper_scan_limit_mm,
                        sm.scan_speed_mm_per_s
                    )
                    @info "Found user-input prompt. Configuring now." cmd
                    write(sm.serial_port,cmd)
                    # wait for error or confirmation
                    while true
                        dat = read(sm.serial_port,UInt8)
                        push!(charbuf, dat)
                        if contains(StringView(charbuf),r"Invalid.+\r\n")
                            @error "Invalid inputs" msg=String(charbuf)
                            close(sm.serial_port)
                            Hsm.transition!(sm, :Error)
                            return Hsm.Handled
                        elseif contains(StringView(charbuf),"Begin scan with these parameters (y) or input new parameters (n)?")
                            write(sm.serial_port,"y\r\n")
                            @info "Parameters accepted"
                            break
                        end
                    end
                    break
                elseif length(charbuf) > 1 && charbuf[end] == UInt8(';')
                    # We are already receiving data
                    @info "Connected to existing data-stream. Will not-reconfigure. Power cycle controller to allow reconfiguration."
                    break
                end
                push!(charbuf, read(sm.serial_port, UInt8))
                if i > 10000
                    error("could not find data or user prompt after 10000 characters.")
                end
            end
        end
    catch err
        @error "Encountered exception while attempting to communicate with controller (after serial port successfully connected)" exception=(err,catch_backtrace())
        close(sm.serial_port)
        Hsm.transition!(sm, :Error)
        return Hsm.Handled
    end

    conf = AeronConfig(
        uri=ENV["PUB_DATA_URI"],
        stream=parse(Int, ENV["PUB_DATA_STREAM"]),
    )
    @info "Publishing OPD measurements" conf
    sm.output_channel = Aeron.publisher(aeron_ctx, conf)

    # start the background DM dithering thread
    sm.readout_task = Threads.@spawn readout_thread(sm)


    Hsm.transition!(sm, :Connected)
    return Hsm.Handled
end

Hsm.on_entry!(sm, :Connected) do 
    return 
end

# Hsm.on_event!(sm, :Connected, :Interlock) do payload
#     event_info = EventMessage(payload, initialize=false)
#     interlock_desired_status = Bool(getargument(Float64, event_info))
#     if interlock_desired_status
#         @warn "It is not currently possible to re-enable the interlock via software"
#         write(sm.interbus, 0x01, 0x32, [0x01, 0x01])# interlock on?
#     else
#         # TODO: not sure about this
#         write(sm.interbus, 0x01, 0x32, [0x00, 0x01])# interlock off 
#     end
#     return Hsm.Handled
# end

# Hsm.on_event!(sm, :Connected, :Emission) do payload
#     event_info = EventMessage(payload, initialize=false)
#     emission_desired_status = Bool(getargument(Float64, event_info))
#     if emission_desired_status
#         write(sm.interbus, 0x01, 0x30, [0x01, 0x00])# laseron
#     else
#         write(sm.interbus, 0x01, 0x30, [0x00, 0x00])# laseroff
#     end
#     return Hsm.Handled
# end

Hsm.on_exit!(sm, :Connected) do
    if !isnothing(sm.serial_port)
        close(sm.serial_port) # closes serial port
        sm.serial_port = nothing
    end
    if !isnothing(sm.readout_task)
        @info "waiting for readout thread to exit"
        try
            fetch(sm.readout_task)
        catch err
            @error "readout thread failed with" err
        end
        sm.readout_task = nothing
        @info "done"
    end
    return
end




# TODO: refactor this.
# Put all state in state machine definition.
# Use the sensorpoll_callback to read from the serial port and place into `charbuf`
# if bytesavailable(sp) > 0.

function readout_thread(sm::FTSHsm)

    charbuf = Vector{UInt8}()
    opd_angstrom_arr = Int64[0] # exactly one long
    sizehint!(charbuf, 512)

    # Clear one OPD measurement before we get going
    for _ in 1:2
        while read(sm.serial_port,UInt8) !=  UInt8('\n')
            continue
        end
    end
    try
        i = 0
        while true
            i += 1
            while true
                if !isempty(charbuf) && charbuf[end] == UInt8('\n')
                    break
                end
                # If the serial port is closed, we'll notice that and stop this thread.
                if isnothing(sm.serial_port)
                    return
                end
                push!(charbuf, read(sm.serial_port, UInt8))
                strview = StringView(charbuf)
            end
            strview = StringView(charbuf)
            tp = tryparse(UInt16, StringView(view(charbuf, 1:5)))
            if isnothing(tp)
                println("Failed to parse: ", string(strview))
            end
            seqno_ifts = Int(tp) + 1 # Since Julia uses 1-based indexing
            colon = strview[6]
            if colon != ';'
                @warn "semi-colon missing. Desync?" strview
            end
            opd_angstrom = tryparse(Int64, StringView(view(charbuf, 7:16)))
            newline = strview[18]
            if newline != '\n'
                @warn "newline missing. Desync?" strview
            end

            # Publish OPD measurement with correlation number from FTS controller hardware
            output_msg = ArrayMessage{DType,1}(sm.output_buffer)
            output_msg.header.TimestampNs = round(UInt64, time()*1e9)
            output_msg.header.correlationId = seqno_ifts
            opd_angstrom_arr .= opd_angstrom
            arraydata!(output_msg, opd_angstrom_arr)
            resize!(sm.output_buffer, sizeof(output_msg))
            Aeron.put!(sm.output_channel, sm.output_buffer)

            splice!(charbuf, 1:18)
        end
    catch err
        @error "Error in readout thread.." exception=(err, catch_backtrace())
        rethrow(err)
    finally
        @info "readout thread stopped."
    end
end
