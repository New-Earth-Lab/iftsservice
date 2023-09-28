using Aeron
using LibSerialPort
using Mmap
include("/opt/spiders/lowfsservice/src/wire-format.jl")


input_conf = AeronConfig(
    channel="aeron:ipc",
    stream=1016,
)


baudrate=115200
portname = "/dev/ttyACM3"


function run(portname, baudrate)
    sp = LibSerialPort.open(portname, baudrate)
    try
        size_img, ElType = Aeron.subscribe(input_conf) do aeronsub
            frame, _ = iterate(aeronsub)
            header = VenomsImageMessage(frame.buffer)

            img = Image(header)
            size(img), eltype(img)
        end
        N_scan_captures = 25000
        
        io_img = open("/mnt/datadrive/DATA/IFTS/mmap-img-5.bin", "w+");
        io_opd = open("/mnt/datadrive/DATA/IFTS/mmap-opd-5.bin", "w+");
        
        @info "Allocating mmap file"
        A_img_vec = mmap(io_img, Vector{ElType}, size_img[1]*size_img[2]*N_scan_captures);
        A_img = reshape(A_img_vec, size_img[1], size_img[2], N_scan_captures)
        A_opd = mmap(io_opd, Vector{Int64}, N_scan_captures)

        # @info "Zeroing file mmap file"
        # A_opd .= 0
        # A_img .= 0

        @info "Ready"

        function inner(A_img, A_opd)
            Aeron.subscribe(input_conf) do aeronsub

                index = -2
                
                frame, _ = iterate(aeronsub)
                header = VenomsImageMessage(frame.buffer)

                # Spin to discard old images cached in the term buffer
                while round(UInt64, time()*1e9) - TimestampNs(header) > 1e-3*1e9
                    frame, _ = iterate(aeronsub)
                    header = VenomsImageMessage(frame.buffer)
                    @info "discarding stale frame"
                end

                initialdiscard = read(sp,String)
                @info "discarding serial port data" initialdiscard
                if '\n' ∈ initialdiscard && initialdiscard[end] != '\n'
                    i = findfirst(==('\n'), initialdiscard)
                    newstr = initialdiscard[i+1:end]
                else
                    newstr = ""
                end

                prev_opd_angstrom = 0
                opd_vel = 0
                prev_opd_vel = 0
                # When scan changes direction, exit (for now; TODO: continuous operation)
                while true

                    # while '\n' ∉ newstr
                    # end

                    if length(newstr) < 18
                        newstr = newstr * read(sp,String)
                    end
                    while length(newstr) >= 18
                        seqno = tryparse(Int64, view(newstr, 1:5))
                        colon = newstr[6]
                        if colon != ';'
                            @warn "colon missing. Desync?" newstr
                        end
                        opd_angstrom = tryparse(Int64, view(newstr, 7:16))
                        newline = newstr[17]
                        if newline != '\n'
                            @warn "newline missing. Desync?" newstr
                        end
                        newstr = newstr[18:end]

                        opd_vel = opd_angstrom - prev_opd_angstrom
                        if index < 0
                            prev_opd_angstrom = opd_angstrom
                            prev_opd_vel = opd_vel
                            index += 1
                            continue
                        end
                        index += 1

                        #  Now grab image
                        header, _ = iterate(aeronsub)

                        header = VenomsImageMessage(frame.buffer)
                        img = Image(header)

                        @info "" seqno opd_angstrom opd_vel prev_opd_vel img[1:4,1:4] 

                        if sign(prev_opd_vel) != sign(opd_vel)
                            return
                        end

                        A_img[:,:,index] .= img
                        A_opd[index] = opd_angstrom

                        prev_opd_angstrom = opd_angstrom
                        prev_opd_vel = opd_vel
                    end
                    


                    # # first_i = last_i = ifts.timeseries_last_i
                    # # wrappedaround = 0
                    # for newvalue in eachsplit(read(sp, String), '\n')
                    #     newvalue_angstroms = tryparse(Int64, newvalue)
                    #     if isnothing(newvalue_angstroms)
                    #         # @warn "Got invalid OPD data from IFTS" newvalue maxlog=10
                    #         continue
                    #     end
                    #     println(newvalue_angstroms)
                    #     # last_i += 1
                    #     # if last_i > length(ifts.timeseries)
                    #     #     wrappedaround += 1
                    #     # end
                    #     # last_i = mod1(last_i,length(ifts.timeseries))
                    #     # ifts.timeseries[last_i] = newvalue_angstroms
                    # end

                end
            end
        end
        inner(A_img,A_opd)
        close(io_img)
        close(io_opd)
    finally
        close(sp)
    end
    println("Done.")
end


run(portname, baudrate)


# Discard first OPD measurement
# Need to pump one trigger through 1-2 times to ensure sequence numbers are matched up.
# This has not been done yet.