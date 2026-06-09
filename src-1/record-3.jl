using Statistics
using Dates
using Aeron
using LibSerialPort
using Mmap
using StringViews
include("/opt/spiders/lowfsservice/src/wire-format.jl")


input_conf = AeronConfig(
    channel="aeron:ipc",
    # stream=1016,
    stream=1006,
)


baudrate=115200
portname = "/dev/ttyACM3"

# Function to check if there is room left in a synchronization channel.
# This uses an internal field so might break in future Julia versions.
isfull(ch::Channel) = begin
    if ch.sz_max===0
        isready(ch)
    else
        length(ch.data) ≥ ch.sz_max
    end
end


function run(portname, baudrate)
    sp = LibSerialPort.open(portname, baudrate)
    try
        size_img, ElType = Aeron.subscribe(input_conf) do aeronsub
            frame, _ = iterate(aeronsub)
            header = VenomsImageMessage(frame.buffer)

            img = Image(header)
            size(img), eltype(img)
        end
        
        # The camera and FTS controller both expose (separate) sequence numbers
        # That we can use to maintain synchronization.
        # We will use them as indices into buffers of OPD position, time of OPD position,
        # camera frame, and time of camera frame.

        # We have three threads.
        # (1) One records incoming camera images, their sequence number, and their 
        # time of capture.
        # (2) Two records incoming OPD measurements.  The camera exposing signal (tint/fps out) 
        # tells the FTS controller when to send these. The FTS controller averages OPD during the exposure
        # and sends it at the end. We receive measurements right after each frame is finished exposing
        # (and so typically right before we receive the frame). The arrival time and sequence number are
        # recorded also.
        # (3) After a turn-around, the third thread is responsible for copying data out of the correct
        # buffer ranges and into a new file on disk.

        # Note for future:
        # The threads (1) and (2) could be combined into a single one that, instead of using blocking
        # calls to wait for images and to wait for OPDs, uses polling. 

        # The full buffer size is about 3x larger than needed giving ample time for the copying to happen
        # before the sequence numbers wrap back around and overwrite it.

        # Because of the sheer amount of data, we allocate these buffers using Mmap so that 
        # the computer can offload parts as needed.
        
        N_buf_size = typemax(UInt16)+1
        @info "Preparing buffers with mmap" N_buf_size


        # We delete any existing buffers and recreate them.
        # This ensures that they are zero-intialized by the memory sub-system
        # without us having to set all elements to zero (which is time-consuming
        # for such large files).
        img_buf_fname = "/mnt/datadrive/DATA/IFTS/mmap-img-buf.bin"
        img_buf_times_fname = "/mnt/datadrive/DATA/IFTS/mmap-img-times-buf.bin"
        opd_buf_fname = "/mnt/datadrive/DATA/IFTS/mmap-opd-buf.bin"
        opd_buf_times_fname = "/mnt/datadrive/DATA/IFTS/mmap-opd-times-buf.bin"
        if isfile(img_buf_fname)
            rm(img_buf_fname)
        end
        if isfile(img_buf_times_fname)
            rm(img_buf_times_fname)
        end
        if isfile(opd_buf_fname)
            rm(opd_buf_fname)
        end
        if isfile(opd_buf_times_fname)
            rm(opd_buf_times_fname)
        end
        
        io_img = open(img_buf_fname, "w+");
        io_img_times = open(img_buf_times_fname, "w+");
        io_opd = open(opd_buf_fname, "w+");
        io_opd_times = open(opd_buf_times_fname, "w+");
        
        # TODO: reverse image buffer dimensions so that memory order is better.
        # We should but the frame
        img_vec = mmap(io_img, Vector{ElType}, size_img[1]*size_img[2]*N_buf_size);
        img = reshape(img_vec, size_img[1], size_img[2], Int(N_buf_size))
        img_times = mmap(io_img_times, Vector{UInt64}, N_buf_size)

        opd = mmap(io_opd, Vector{Int64}, N_buf_size)
        opd_times = mmap(io_opd_times, Vector{UInt64}, N_buf_size)

        @info "Ready"
        GC.gc()
        GC.enable_logging()
        # Both input streams are buffered so it's actually okay if we occaisionally
        # pause to GC. Still better to avoid allocations where possible.
        # The only issue is that the time associated with an OPD measurement will not
        # be accurate since we record that time ourselves.


        # A full scan uses just under half the buffer.
        # Therefore we can't fall more than one scan behind.
        # (we take one out and start writing, next value can arrive, but not one more)
        # The value in the channel is the sequence number of the OPD measurement to look
        # backwards from.
        channel = Channel{UInt16}(1)

        # We start these on separate threads
        t1 = Threads.@spawn camerathread(img,img_times)
        t2 = Threads.@spawn opdthread(sp, opd,opd_times,channel)

        errormonitor(t1)
        errormonitor(t2)
        
        # This continues until interrupted
        writethread(img,img_times,opd,opd_times,channel)

        # We don't wait for the two background threads to exit before we close

        close(io_img)
        close(io_opd)
    finally
        close(sp)
    end
    println("Done.")
end


function camerathread(img_buf, img_times_buf)
    Aeron.subscribe(input_conf) do aeronsub

        frame, _ = iterate(aeronsub)
        header = VenomsImageMessage(frame.buffer)
        img = Image(header) # This will be updated in place

        # Spin to discard old images cached in the term buffer
        while round(UInt64, time()*1e9) - TimestampNs(header) > 1e-3*1e9
            frame, _ = iterate(aeronsub)
            header = VenomsImageMessage(frame.buffer)
            @info "discarding stale frame"
        end
        @info "Recording frames"

        # Iterate over incoming camera frames from aeron feed
        for frame in aeronsub


            # Note: this sequence number must be enabled in the CRED2 settings.
            seqno_camera = Int(reinterpret(UInt16, Int16(img[1,1]))) + 1 # Since Julia uses 1-based indexing
            
            # Record image into buffer
            img_buf[:,:,seqno_camera] .= img

            # Record sequence number
            img_times_buf[seqno_camera] = TimestampNs(header)

        end
    end
end


function opdthread(sp, opd_buf, opd_times_buf, channel)
    @info "Waiting for serial port"

    charbuf = Vector{UInt8}()
    sizehint!(charbuf, 512)

    while read(sp,UInt8) !=  UInt8('\n')
        continue
    end
    @info "Recording OPDs"

    prev_opd_angstrom = 0
    opd_vel = 0
    prev_opd_vel = 0
    while true

        while isempty(charbuf) || charbuf[end] != UInt8('\n')
            push!(charbuf, read(sp, UInt8))
        end
        strview = StringView(charbuf)
        seqno_ifts = Int(tryparse(UInt16, view(strview, 1:5))) + 1 # Since Julia uses 1-based indexing
        colon = strview[6]
        if colon != ';'
            @warn "colon missing. Desync?" strview
        end
        opd_angstrom = tryparse(Int64, view(strview, 7:16))
        newline = strview[17]
        if newline != '\n'
            @warn "newline missing. Desync?" strview
        end
        splice!(charbuf, 1:17)

        opd_vel = opd_angstrom - prev_opd_angstrom

        # Record OPD into buffer
        opd_buf[seqno_ifts] = opd_angstrom

        # Record sequence number
        opd_times_buf[seqno_ifts] = round(UInt64, time()*1e9)
        # @info "OPD" opd_angstrom

        # Logic for determining the starts and stops of scans.
        # This is used to kick thread (3) into motion periodically
        # copying out the correct parts of the buffers.
        # We don't have to determine this bracketing here,
        # just notify that it's happened.

        # Trigger buffer copy-out at each turn-around.
        if sign(prev_opd_vel) != sign(opd_vel)
            @info "Scan turn around."
            # At first I thought we should just use an edge triggered condition
            # so that if thread three falls behind then we just miss 
            # writing out one scan instead of constantly falling further behind.
            # This is compared to a channel where these values would queue up.
            # But we need a way to communicate the most recent OPD sequence number 
            # for the bracketting detection logic. This suggests a channel
            # Solution! use a channel with a max of 2
            # Can I find a way to see if it's full before we put?

            if isfull(channel)
                @warn "Writer thread is not keeping up. Scan discarded!"
            else
                put!(channel, seqno_ifts)
            end

        end

        prev_opd_angstrom = opd_angstrom
        prev_opd_vel = opd_vel
    end
end


function writethread(img,img_times,opd,opd_times,channel)
    # Discard initial partial scan (we always want to include the centreburst
    # and we can't be sure we have in the first partial scan)
    # TODO: if we just powered up and told the IFTS controller to start, 
    # then actually we do know the first scan is complete. Otherwise, we might
    # have connected at any point. TODO is to let us keep the first scan in that case.
    @info "Waiting for initial scan turn-around"
    take!(channel)

    # Loop forever writing our scans out
    while true
        # Wait for and receive the OPD sequence number where we have turned around
        opd_seqno_scan_end = take!(channel) - 0x1
        # Determine our direction of motion right before this
        opd_direction_scan_end = opd[opd_seqno_scan_end] - opd[opd_seqno_scan_end-0x1]
        # Look backwards to find the previous turn around
        opd_seqno_scan_start = opd_seqno_scan_end
        # Note: start and endpoints are "closed" / "inclusive".
        # Avoid looping forever if the velocity never changed (should never happen)
        i = 0
        while i < typemax(UInt16)
            opd_seqno_scan_start -= 0x1 # This must wrap around using modulo arithmetic
            opd_direction = opd[opd_seqno_scan_start+1] - opd[(opd_seqno_scan_start-0x1)+1]
            if sign(opd_direction) != sign(opd_direction_scan_end)
                break
            end
        end
        if i==typemax(UInt16)
            @error("Could not determine starting point for scan. This should not happen!")
            continue
        end
        # TODO: for some reason this detection logic is failing for the first 1-2 scans.
        @info(
            "Bracket",
            opd[opd_seqno_scan_start],
            opd[opd_seqno_scan_end],
            opd_seqno_scan_start,
            opd_seqno_scan_end,
        )
        #     median_opd_step_angstrom=median(diff(opd[opd_seqno_scan_start:min(end,opd_seqno_scan_end)])),
        #     median_opd_time_step_ms=median(diff(opd_times[opd_seqno_scan_start:min(end,opd_seqno_scan_end)]))/1e6,
        #     # median_img_time_step_ms=median(diff(img_times[opd_seqno_scan_start:min(end,opd_seqno_scan_end)]))/1e6
        # )

        # # Check count of images and count of OPD measurements over this time
        # start_time = opd_times[opd_seqno_scan_start+1]
        # end_time  = opd_times[opd_seqno_scan_end+1]

        # istart_img = argmin(abs.(img_times .- start_time))
        # iend_img = argmin(abs.(img_times .- end_time))
        # # Handle wrap-around
        # if iend_img < istart_img
        #     frame_counts = typemax(UInt16) + 1 - iend_img + istart_img
        # else
        #     frame_counts = iend_img - istart_img
        # end
        # if opd_seqno_scan_end < opd_seqno_scan_start
        #     opd_counts = typemax(UInt16) + 1 - opd_seqno_scan_end + opd_seqno_scan_start
        # else
        #     opd_counts = Int(opd_seqno_scan_end-opd_seqno_scan_start)
        # end
        # @info "Counts" frame_counts  opd_counts
    
        # Now we must determine the offset between the camera image sequence numbers and the OPD sequence numbers.
        # We do this by looking at their respective timestamps over this window.
        # check_at_index = UInt16((opd_seqno_scan_end + opd_seqno_scan_start)÷0x2)
        # smallest_time_diff = Inf
        # bestoffset = 0x0
        # for offset in 0x0:typemax(UInt16)
        #     timediff = 0.0
        #     timediff += opd_times[check_at_index+1] - img_times[offset+1]
        #     if abs(timediff) < abs(smallest_time_diff)
        #         smallest_time_diff = timediff
        #         bestoffset = offset
        #     end
        # end
        # @info "synchronization" smallest_time_diff_ms=smallest_time_diff/1e6 bestoffset

        smallest_time_diff = Inf
        closest_index_1 = 0x0
        for i in 1:length(img_times)
            timediff = opd_times[opd_seqno_scan_start+1] - img_times[i]
            if abs(timediff) < abs(smallest_time_diff)
                smallest_time_diff = timediff
                closest_index_1 = i
            end
        end

        smallest_time_diff = Inf
        closest_index_2 = 0x0
        for i in 1:length(img_times)
            timediff = opd_times[opd_seqno_scan_end+1] - img_times[i]
            if abs(timediff) < abs(smallest_time_diff)
                smallest_time_diff = timediff
                closest_index_2 = i
            end
        end
        # TODO: handle wrap-around
        if closest_index_2 < closest_index_1
            imgs_recorded=closest_index_2-closest_index_1
        else
            imgs_recorded=closest_index_2-closest_index_1
        end
        opds_recorded=Int(opd_seqno_scan_end-opd_seqno_scan_start)
        @info "synchronization" 

        if opds_recorded != imgs_recorded
            @warn "the sequence number range of images and OPDs do not match. Skipping cube." imgs_recorded opds_recorded
            continue
        end

        # Do the outputting
        timestamp = string(Dates.now())
        @info "Writing"  timestamp
        img_buf_fname = "/mnt/datadrive/DATA/IFTS/out-img-$timestamp.bin"
        img_buf_times_fname = "/mnt/datadrive/DATA/IFTS/out-img-times-$timestamp.bin"
        opd_buf_fname = "/mnt/datadrive/DATA/IFTS/out-opd-$timestamp.bin"
        opd_buf_times_fname = "/mnt/datadrive/DATA/IFTS/out-opd-times-$timestamp.bin"
        
        io_img = open(img_buf_fname, "w+");
        io_img_times = open(img_buf_times_fname, "w+");
        io_opd = open(opd_buf_fname, "w+");
        io_opd_times = open(opd_buf_times_fname, "w+");
 
        # Note that this is strictly less than our buffer length since 
        # it just contains one scan.
        N_buf_size=imgs_recorded
        
        size_img = size(img)
        output_img_vec = mmap(io_img, Vector{eltype(img)}, size_img[1]*size_img[2]*N_buf_size);
        output_img = reshape(output_img_vec, size_img[1], size_img[2], Int(N_buf_size))
        output_img_times = mmap(io_img_times, Vector{UInt64}, N_buf_size)

        output_opd = mmap(io_opd, Vector{Int64}, N_buf_size)
        output_opd_times = mmap(io_opd_times, Vector{UInt64}, N_buf_size)

        for i in 1:N_buf_size
            output_opd[i] = opd[mod1(opd_seqno_scan_start+i-1, typemax(UInt16))]
            output_opd_times[i] = opd_times[mod1(opd_seqno_scan_start+i-1, typemax(UInt16))]
            output_img_times[i] = img_times[mod1(closest_index_1+i-1, typemax(UInt16))]
        end

        @time for i in 1:N_buf_size
           for j in 1:size_img[1], k in 1:size_img[2]
                output_img[j,k,i] = img[j,k,mod1(closest_index_1+i-1, typemax(UInt16))]
            end
        end

        close(io_img)
        close(io_img_times)
        close(io_opd)
        close(io_opd_times)


        @info "written."

    end
end

run(portname, baudrate)


# Discard first OPD measurement
# Need to pump one trigger through 1-2 times to ensure sequence numbers are matched up.
# This has not been done yet.