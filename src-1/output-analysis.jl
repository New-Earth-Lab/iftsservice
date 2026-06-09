close(io_img)
close(io_opd)

##
using Mmap


img_buf_fname = "/mnt/datadrive/DATA/IFTS/out-img.bin"
img_buf_times_fname = "/mnt/datadrive/DATA/IFTS/out-img-times.bin"
opd_buf_fname = "/mnt/datadrive/DATA/IFTS/out-opd.bin"
opd_buf_times_fname = "/mnt/datadrive/DATA/IFTS/out-opd-times.bin"

   
io_img = open(img_buf_fname, "r");
io_img_times = open(img_buf_times_fname, "r");
io_opd = open(opd_buf_fname, "r");
io_opd_times = open(opd_buf_times_fname, "r");


# size_img = (384, 340)
size_img = (256,200)


img_times = collect(mmap(io_img_times, Vector{UInt64}))
N_buf_size = length(img_times)
img_vec = mmap(io_img, Vector{Int16})#, size_img[1]*size_img[2]*N_buf_size);
img = collect(reshape(img_vec, size_img[1], size_img[2], Int(N_buf_size)))

opd = collect(mmap(io_opd, Vector{Int64}))
opd_times = collect(mmap(io_opd_times, Vector{UInt64}))

using AstroImages

dark = parent(load("/mnt/datadrive/DATA/CRED2-IFTS/dark.fits"))
img = Float32.(img) .- dark

close(io_img)
close(io_img_times)
close(io_opd)
close(io_opd_times)
##
save("/mnt/datadrive/DATA/2023-10-10/analysis/interferogram-cube.fits", img)
save("/mnt/datadrive/DATA/2023-10-10/analysis/interferogram-opd.fits", opd)
##
using Plots
plot(opd_times)
plot!(img_times)
##
plot(opd_times, opd)
##
using Statistics
dark = median(parent(img)[1:50,1:50,:],dims=(1,2))[:]
# plot(opd, dark,)
##
ts = mean(img[170:210,140:170,:],dims=(1,2))[:]
dark .-= mean(dark)
# ts = mean(img,dims=(1,2))[:]
# bias = Float32.(mean(img[375:end, 330:end,:],dims=(1,2)))
# ts .-= dark[:]
# ts = sum(img[360:end,10:40,:],dims=(1,2))[:]
ts .-= mean(ts).- dark
plot(opd, ts)
# plot!(opd, t2)
# plot(opd, dark)

## Look at scan quality
using FFTW,DSP
freqs = fftfreq(length(opd), 1/median(diff(opd_times)./1e9))
plot(freqs[1:end÷2], (abs.(fft(diff(opd).*DSP.Windows.hamming(length(opd)-1) )[1:end÷2])),xlabel="frequency (Hz)",ylabel="OPD (arb)")
xlims!(0,NaN)
ylims!(0,60e3)






##

using FINUFFT

# desired number of Fourier modes (uniform outputs)

# Truncate to a symmetrical scan using a window function
using DSP
# max_opd_trunc = min(abs(minimum(opd)),maximum(opd))
max_opd_trunc = 5000000
# direction check
if opd[end÷2] < opd[end÷2+1] # forwards
    mask = findfirst(-max_opd_trunc .< opd)+100:findlast(opd .< max_opd_trunc)-100
else # backwards
    mask = findfirst(max_opd_trunc .> opd):findlast(-max_opd_trunc .< opd)
end
win = Windows.cosine(length(mask))

tsw = convert(Vector{Float32},ts[mask] .* win)

plot(opd[mask].*1e-10./1e-3, tsw, xlabel="OPD(mm)", ylabel="ADU")




## Perform non-uniform FFT

# We need to pick a scale factor to output the spectrum with the spacing that we want.
# angstrom_to_arb_scalefact = Float32(1 ./ (10_000_000) .* 1f0pi)
M_fourier_modes = 2500
max_opd_angstrom = 5e-3/1e-10
dk_scalefactor = 2*max_opd_angstrom/M_fourier_modes
fourier_mode_numbers_out = (-M_fourier_modes/2:(M_fourier_modes/2-1))
questionmark_out = dk_scalefactor * fourier_mode_numbers_out

# dk = 2*kmax/M;              % spacing of target k grid
# k = dk * (-M/2:(M/2-1));    % a particular uniform M-grid of this spacing


# fhat = FINUFFT.nufft1d1(Float32.(dk_scalefactor*opd[mask]), ComplexF32.(tsw), +1, 1e-6, M_fourier_modes) # type 1, requesting M modes
# wavenums_out = Float32.(   (1/2000e-9):(1/1200e-9 - 1/1205e-9):(1/200e-9)  )
# wavenums_out = Float32.(   (1/20000e-9):(1/1200e-9 - 1/1205e-9):(1/20e-9)  )
wavenums_out = Float32.(   (1/2000e-9):(1/1200e-9 - 1/1205e-9):(1/20e-9)  )

# The "strengths" or amplitudes must be complex normalized to 1
cj = ComplexF32.(tsw)
# cj = ComplexF32.(sin.(opd[mask]./1e5) .* win)
# cj ./= maximum(abs, cj)

fhat = FINUFFT.nufft1d3(
    # Float32.(opd[mask] .* 1f-10),
    circshift(Float32.(opd[mask] .* 1f-10), 50),
    cj,
    +1,
    1e-8,
    wavenums_out
)
plot(wavenums_out, abs.(fhat),
    xlabel="wavenumber? (m)",
    ylabel="arb",
    framestyle=:box
    )

##
# waveout_m = 1 ./ wavenums_out
# dlamba_dnu = abs.([0; diff(wavenums_out)./diff(waveout_m)])
# plot(waveout_m, abs.(fhat) .* dlamba_dnu)


##
P = finufft_makeplan(
    # Type-1 non-uniform FFT
    # Go from an unven grid of points to an even grid of "frequencies" (actually wavenumbers)
    1, # type
    # Number of output frequencies
    N_fourier_modes,
    # if >=0, uses + sign in exponential, otherwise - sign.
    1,
    # Number of transforms
    1,
    # Tolerence
    1e-6,
    dtype=Float32,
    # kwargs...
)

# Set number of input points from scan

# FINUFFT requires us to use a periodicity of our input points lying in the domain
# (-3pi,3pi). We rescale our coordinates such that our circular domain
# extends to the longest scan we plan to make (25,000,000 angstrom = 2.5cm)

# FINUFFT.finufft_setpts!(P, opd[mask] .* angstrom_to_arb_scalefact)
FINUFFT.finufft_setpts!(P, circshift(opd[mask] .* dk_scalefactor,0)) # circshift is just for testing alignment of OPD stream


# win = Float32.(Windows.cosine(length(mask)))
# wincube = (
#     img[100:200,150:250,mask] .- 
#     mean(img[100:200,150:250,mask],dims=3)
# ) .* reshape(win,1,1,:)


# # ff = complex.(wincube[91,26,:])
# ff = ComplexF32.(sum(wincube,dims=(1,2))[:])
ff = ComplexF32.(tsw)
out = zeros(ComplexF32, N_fourier_modes)
@time finufft_exec!(P, ff, out)

# determining "frequencies" (actually wavenumbers)
# fftfreq returns [0:n÷2-1; -n÷2:-1]  * fs/n   where n is the number of frequencies
# and 
# fftfreqsout = [0:N÷2-1; -N÷2:-1] ./ (angstrom_to_arb_scalefact)/N
# The above matches fftw but does not appear to match FINUFFT.
# Use instead:
# fftfreqsout_perAngstrom = [-N_fourier_modes÷2:-1; 0:N_fourier_modes÷2-1;] #.* (angstrom_to_arb_scalefact) ./ N_fourier_modes
fftfreqsout_perAngstrom = [-N_fourier_modes÷2:-1; 0:N_fourier_modes÷2-1;] ./ (angstrom_to_arb_scalefact) .* N_fourier_modes
fftfreqsout_per_m = fftfreqsout_perAngstrom .* 1f0
# fftfreqsout_per_m = fftfreqsout_perAngstrom .* 1f-10
plot(fftfreqsout_per_m[fftfreqsout_per_m.>0], abs.(out[fftfreqsout_per_m.>0]))#, scale=:log10)


## now calculate actual light frequencies
waveout_m = 1 ./ fftfreqsout_per_m

dlamba_dnu = abs.([0; diff(fftfreqsout_per_m)./diff(waveout_m)])

# plot(fftfreqsout_per_m, abs.(out), yscale=:log10)
plot(waveout_m, abs.(out) .* dlamba_dnu, yscale=:log10)